# Sysctl And Firewall

This page records the current kernel and firewall posture. It is descriptive:
the Nix modules remain the source of truth.

## Shared Baseline

`modules/networking/sysctl-base.nix` is imported by `yifuwuqi`, `yirukou`,
and `yitaishi`.

It sets low-risk host hardening defaults:

- TCP syncookies enabled.
- RFC 1337 TIME-WAIT protection enabled.
- IPv4 and IPv6 ICMP redirects disabled.
- IPv4 secure redirects and sent redirects disabled.
- IPv4 and IPv6 source routing disabled.
- Broadcast pings and bogus ICMP errors ignored.
- `vm.vfs_cache_pressure = 50`.

`modules/networking/ipv6.nix` is also shared. It keeps `networking.enableIPv6`
on, disables temporary/privacy addresses for real with
`IPv6PrivacyExtensions = false`, and writes a `gai.conf` policy that ranks the
local ULA `fd75:c55f:6d19::/48` above IPv4 and IPv4 above every other IPv6
range, including Tailscale's `fd7a:115c:a1e0::/48`. Internal names therefore
use the ULA while public destinations stay on IPv4.

## yifuwuqi Server Tuning

`hosts/yifuwuqi/networking/sysctl.nix` treats `yifuwuqi` as a service endpoint,
not as the LAN router.

Current behavior:

- Uses BBR congestion control with `tcp_bbr` loaded.
- Uses `fq` as the default queue discipline for paced TCP flows.
- Allows 64 MiB receive and send socket buffers.
- Increases backlog and SYN backlog for service bursts.
- Keeps TCP keepalive at `300 / 3 / 30`.
- Enables aggressive PMTU probing with `net.ipv4.tcp_mtu_probing = 2`.
- Uses `vm.swappiness = 100` because zram is preferred for service and AI
  workloads.

## yirukou Router Tuning

`hosts/yirukou/networking/sysctl.nix` treats `yirukou` as a public-facing
router.

Current behavior:

- Enables IPv4 and IPv6 forwarding globally. IPv6 forwarding is still required
  for Tailscale and for routing between the two LAN ULA segments, even though
  no IPv6 traffic leaves the LAN. Neither WAN accepts RA: both set
  `IPv6AcceptRA = "no"` and `LinkLocalAddressing = "no"` in their `.network`
  units, so no `accept_ra` sysctl is needed.
- Loose reverse-path filtering is set on yirukou itself. Tailscale maps
  `routingMode = "both"` to `useRoutingFeatures = "server"`, which does not
  enable loose RPF. yifuwuqi inherits loose RPF from Tailscale client mode.
- Uses `fq_codel` to reduce router egress bufferbloat.
- Keeps router socket buffers at 16 MiB maximum.
- Sizes packet backlog and poll budget for forwarding.
- Raises conntrack capacity to `262144`.
- Disables automatic conntrack helpers.
- Shortens generic, UDP, established TCP, and TCP teardown conntrack timeouts.
- Enables `net.ipv4.tcp_fwmark_accept` and
  `net.ipv4.fib_multipath_use_neigh` as policy-routing foundations.
- Uses low swap tendency with `vm.swappiness = 10`.
- Keeps a 64 MiB free-memory reserve through `vm.min_free_kbytes = 65536`.

## yirukou Firewall

`hosts/yirukou/networking/firewall.nix` uses the NixOS nftables backend with
forward filtering enabled. Named nft sets (`wan_ifaces`, `internal_ifaces`,
`wan_bogon_v4`) are shared with `nixos-fw` via `mkBefore`.
Denies run in `yirukou-edge` (`raw` and `filter - 10`) before `nixos-fw`.
Port opens and LAN-to-WAN accepts stay in `networking.firewall`, which is
policy drop.

Internal interfaces:

- `br0`
- `enp2s0.42`
- `tailscale0`

WAN interfaces:

- `enp7s0`
- `enp6s0`

Allowed internal services:

- `br0` (LAN): TCP `53`, `80`, `443`, `853`, `3443`, `24212` (SSH); UDP `53`, `67`, `853`
- `enp2s0.42` (Untrusted): TCP `53`, `853`, `3443`; UDP `53`, `67`, `853` (HTTP, HTTPS, and SSH are blocked)

Edge hardening:

- Invalid state is dropped by `nixos-fw` itself, in both the input and forward
  conntrack vmaps.
- IPv4 ICMP is allowed from internal interfaces. ICMPv6 is accepted by
  `nixos-fw` `input-allow` except redirects and node-info queries.
- WAN IPv4 ping is rate-limited to `5/second` by an accept in
  `networking.firewall`. No WAN ICMPv6 rule is needed, since all WAN IPv6 is
  dropped.
- Raw prerouting drops spoofed/bogon IPv4 sources arriving on WAN, and drops
  all IPv6 arriving on either WAN interface. An IPv6 bogon set is not active
  while that drop exists; it belongs with a future GUA uplink
  ([IPv6 ULA vs GUA](ipv6-ula-gua.md)).
- The `yirukou-edge` input, output, and forward chains drop IPv6 on both WAN
  interfaces in every direction. No WAN RA, ND, or DHCPv6 exemption chain
  exists, because the WANs carry no IPv6 at all.
- NAT44 masquerades traffic from internal interfaces to WAN; NAT66 is absent
  and there is no IPv6 egress path.
- `tailscale0` connections to `10.42.0.1` TCP `80`/`443`/`3443` are source-NATed
  to `10.42.0.1` by the `yirukou-nat` input chain, so nginx admits subnet-route
  Tailnet clients under its LAN allowlist.
- Plain DNS (TCP/UDP 53) from `br0`, VLAN 42, and `tailscale0` is explicitly
  DNAT-redirected per interface to local AdGuard Home bind addresses unless the
  destination is already a yirukou AGH bind address (IPv4 or the segment ULAs),
  Tailscale MagicDNS (`100.100.100.100` or `fd7a:115c:a1e0::53`), or (from
  `br0` and `tailscale0`) a yifuwuqi stub listener address.
- Off-net DoT/DoQ (TCP/UDP 853) and DoH/DoH3 (TCP/UDP 443 to
  `publicDnsResolvers.ipv4`) from those interfaces to WAN are rejected with
  TCP RST / ICMP port-unreachable. AdGuard DDR advertises DoH on TCP 3443 and
  DoQ on 853. nginx serves only `/dns-query` over TLS on `10.42.0.1:3443` for
  LAN and VLAN 42, then forwards to AdGuard's loopback HTTP listener.

Forwarding behavior:

- Internal IPv4 may forward to either WAN; internal IPv6 may not forward to a
  WAN in either direction, so LAN IPv6 stays on the LAN.
- The LAN (`10.42.0.0/24` and `fd75:c55f:6d19:1::/64`) and the untrusted VLAN
  (`10.42.42.0/24` and `fd75:c55f:6d19:2::/64`) are isolated from each other
  across all forwarding traffic.
- Tailscale clients may reach the LAN subnet `10.42.0.0/24`. Established LAN
  replies return through the `nixos-fw` forward conntrack vmap.

That explicit Tailscale forwarding is what makes tailnet clients able to reach
LAN addresses through the advertised subnet, not only direct Tailscale IPs.

## yifuwuqi Firewall

`hosts/yifuwuqi/networking/firewall.nix` enforces default-deny on `eno1` and
configures least-privilege rules for container traffic to the host:

- Allowed on `tailscale0`: SSH (`24212`), the `systemd-resolved` stub (`53`),
  and NFSv4.2 (`2049` TCP, tailnet-only).
- Allowed on `eno1` (LAN): SSH, the `systemd-resolved` stub (`53`), and the
  `workd` dev servers (`3000`, `6006`). The port rules are family-agnostic, so
  they cover LAN IPv4 and the ULA `fd75:c55f:6d19:1::2` alike; no explicit `ip6`
  rules are required. There is no application port on this list: every
  nginx-frontable backend binds loopback or the LAN address and is reached
  through the local ingress.
- Gateway traffic: `yirukou` reaches the mTLS ingress (`24120`) and nothing
  else; it is also the resolver, so no DNS port is opened on this host for it.
- Inter-host egress: see
  [Inter-Host Egress Allowlist](#inter-host-egress-allowlist).
- Container least-privilege isolation:
  - DNS resolution: UDP/TCP `53` allowed from container subnets
    (`10.88.0.0/16`, `10.89.0.0/24`, `172.17.0.0/16`, `172.18.0.0/16`).
    `yifuwuqi-dns` (`dstnat` prerouting) redirects any container query aimed at
    a non-local destination (`fib daddr type != local`) to `10.42.0.2:53`,
    preserving local `aardvark-dns` bridge gateways while capturing hardcoded
    external resolvers. Off-net container DoT/DoQ (`853`) and DoH (`443` to
    `publicDnsResolvers.ipv4`) are rejected in `forward`.
  - Scoped host API access: TCP `24888` (SearXNG for firecrawl) allowed only
    from application container subnets; Cloudflared is excluded.
  - Default drop: All other host ports (SSH `24212`, Cockpit `24091`, PostgreSQL `5432`, Valkey `24379`, Prometheus `24090`, NFS `2049`, Exporters) are dropped for container subnets.
  - Cloudflared has the static `10.89.0.2` source on `cloudflared0`; its only
    explicit TCP host allowance is SSH `24212`, and it is excluded from the
    application API rule.
- The active forwarding configuration enables `filterForward`. It installs a
  default-drop forward chain:
  container sources are logged at a rate limit and dropped for private IPv4
  destinations, then may leave only through `eno1` or `enp4s0`.
  `tailscale0 -> enp4s0` remains allowed only for `192.168.0.1/32`.
- NixOS accepts DNAT before custom forward rules. FlareSolverr is consequently
  loopback-published; the remaining published container ports move behind the
  local ingress in Service Security Phase 3.

## Interface-Level Listener Exceptions

Interface-level listener exceptions are explicit by policy: every port a host
opens on a real interface is a recorded exception with the reason it is not an
nginx vhost, and everything nginx can front binds loopback or a host address
behind the local ingress instead — its interface rule is deleted, not
narrowed. The closed list is the `listenerExceptions` table in
`nix/checks/contracts/networking.nix`, guarded by the `listener-exposure` eval contract, and it is
deliberately hand-written rather than derived: a derived table would restate
the firewall and notice nothing, while a closed list fails evaluation in both
directions — a new interface port with no recorded disposition, and a row
whose port no longer exists. A port list attached to an interface in
`trustedInterfaces` is always a finding on the same principle: `nixos-fw`'s
input chain accepts the whole interface before `input-allow` is consulted, so
the list reads as a scope and enforces nothing.

What may keep an interface rule at all:

- a non-HTTP protocol nginx cannot front (DNS, DoT/DoQ, NFSv4.2, DHCP,
  WireGuard transport);
- direct SSH (`24212`): the recovery lane. SSH must stay reachable when nginx
  or the mTLS material is broken, because it is the path used to repair them —
  certificate generation and delivery (`mtls-pki-generate`) ride SSH — so it
  depends on neither and is never fronted by nginx;
- the `workd` dev servers (`3000`, `6006`): a recorded exception because the
  application declines to bind loopback. They are HTTP and could become
  vhosts, which is exactly why the exception is written down rather than
  folded into the non-HTTP list; removing them later is a one-line firewall
  edit plus two table rows, and the contract fails evaluation if either half
  is done alone.

The per-port dispositions live in the contract's table; this section records
the policy, not the table.

## Inter-Host Egress Allowlist

`modules/services/mtls/default.nix` installs an `mtls-peer` table on `yifuwuqi` and
`yirukou` only (the module's `peer` is a two-host relation and throws
elsewhere). It hooks `output` at `priority filter`, jumps on `ip daddr` /
`ip6 daddr` sets built from the peer's registry addresses, and in the jumped
chain:

- returns established and related connections, ICMP and ICMPv6 unchanged;
- returns the allowlisted ports, derived from the registry rather than retyped:
  `24120` ingress, SSH (`24212` and 22) and UDP `41641`; `yirukou` additionally
  admits `853` (the resolver hop) and `443` (public vhosts);
- logs everything else, rate-limited to `5/second burst 10 packets`, prefix
  `mtls-peer:`, and accepts.

Nothing is rejected. The table is a detector, not an admission gate: admission
is already enforced by the peer client certificates, the per-location nginx
allowlists and the per-interface firewall, and the output hook cannot
distinguish a Tailnet client's forwarded traffic from the host's own. Because it
only sees locally generated packets, routed Tailnet and WAN traffic never
reaches it.

`networking.nftables.checkRuleset` is on by default, so `nft --check` runs on
the rendered ruleset during every build and a malformed table fails the
build rather than the boot.

## Source Files

- `modules/networking/sysctl-base.nix`
- `modules/networking/ipv6.nix`
- `hosts/yifuwuqi/networking/sysctl.nix`
- `hosts/yifuwuqi/networking/firewall.nix`
- `hosts/yirukou/networking/sysctl.nix`
- `hosts/yirukou/networking/firewall.nix`
- `modules/networking/sinkhole.nix`
