# Host Profile: yirukou (Edge Router & Gateway)

`yirukou` is the primary perimeter authority, default gateway, and reverse proxy for the homelab infrastructure.

______________________________________________________________________

## 1. System & Hardware Specifications

| Component               | Specification                                                                                                                                                                                                                                                                                   |
| ----------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Role**                | Perimeter Router, Firewall, DHCP, Reverse Proxy, Primary DNS                                                                                                                                                                                                                                    |
| **Architecture**        | `x86_64-linux` (Intel Multi-NIC Platform)                                                                                                                                                                                                                                                       |
| **Kernel & Boot**       | Standard kernel with `modules/boot-common.nix`, systemd-boot                                                                                                                                                                                                                                    |
| **Filesystems**         | Impermanent tmpfs `/` (`2 GiB`, wiped on boot) + Ext4 `/persist` (`685d4cb2-aba3-44d5-b9ba-20a9692ff385`, initrd binds `/nix`, `/var/log`, `/var/lib/nixos`, stage-2 persistence in `hosts/yirukou/storage/default.nix`), dedicated Swap (`29757075-8a2d-4171-af0f-1027608f9641`), VFAT `/boot` |
| **Power Profile**       | Headless server mode, power management sleep states disabled                                                                                                                                                                                                                                    |
| **System Profile**      | Minimal appliance (`bash`, no Home Manager/docs/`nix-ld`/generic firmware; dev tools on demand via `nix develop`), monitoring intact                                                                                                                                                            |
| **Secrets Integration** | Sops-nix with host ED25519 SSH key (`/persist/keys/ssh/ssh_host_ed25519_key`)                                                                                                                                                                                                                   |

______________________________________________________________________

## 2. Network Topology & Interfaces

```text
                                  ┌────────────────────────┐
                                  │      Internet Uplinks  │
                                  └────┬──────────────┬────┘
           Primary WAN (enp7s0, metric 100)    │      │ Fallback WAN (enp6s0, metric 200)
                                       ▼      ▼
                        ┌──────────────────────────────────────┐
                        │     wan-monitor Gateway Failover     │
                        │ (probes, owns primary default route) │
                        └──────────────────┬───────────────────┘
                                           │
                        ┌──────────────────▼───────────────────┐
                        │               yirukou                │
                        │   ┌──────────────────────────────┐   │
                        │   │ Bridge br0 (10.42.0.1/24)    │   │
                        │   │ ├── enp5s0                   │   │
                        │   │ ├── enp4s0                   │   │
                        │   │ └── enp3s0                   │   │
                        │   └──────────────────────────────┘   │
                        │   ┌──────────────────────────────┐   │
                        │   │ VLAN 42 (enp2s0.42)          │   │
                        │   │ ├── 10.42.42.1/24            │   │
                        │   │ └── fd75:c55f:6d19:2::1/64  │   │
                        │   └──────────────────────────────┘   │
                        │   ┌──────────────────────────────┐   │
                        │   │ Tailscale (100.69.0.1/32)    │   │
                        │   │ └── Subnet Router + Exit Node│   │
                        │   └──────────────────────────────┘   │
                        └──────────────────────────────────────┘
```

### Interface Assignments

| Interface    | Type        | Address / Subnet                          | Role                                                                                                           |
| ------------ | ----------- | ----------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| `enp7s0`     | Physical    | Dynamic DHCPv4, IPv6 disabled             | Primary WAN uplink (route metric 100)                                                                          |
| `enp6s0`     | Physical    | Dynamic DHCPv4, IPv6 disabled             | IPv4-only fallback uplink (route metric 200)                                                                   |
| `br0`        | Bridge      | `10.42.0.1/24`, `fd75:c55f:6d19:1::1/64`  | Trusted LAN bridge bridging physical ports `enp5s0`, `enp4s0`, `enp3s0`                                        |
| `enp2s0.42`  | 802.1Q VLAN | `10.42.42.1/24`, `fd75:c55f:6d19:2::1/64` | Untrusted / Guest VLAN 42 on parent port `enp2s0`                                                              |
| `tailscale0` | Tunnel      | `100.69.0.1/32`                           | Tailscale mesh interface (`both` mode: subnet router + exit node, `acceptDns = false`, `acceptRoutes = false`) |

Both WANs are IPv4-only (`DHCP = "ipv4"`, `IPv6AcceptRA = "no"`,
`LinkLocalAddressing = "no"`). IPv6 exists only on the LAN segments as a static
ULA out of `fd75:c55f:6d19::/48`, advertised by RA with `RouterLifetimeSec = 0`
plus RDNSS, so clients get an address and a resolver but no IPv6 default route.
There is no prefix delegation, no global IPv6 address, and no IPv6 internet
egress by design; privacy/temporary addresses are disabled. See
[IPv6 ULA vs GUA](../networking/ipv6-ula-gua.md).

______________________________________________________________________

## 3. Core Network Services

### 3.1 Gateway Failover (`wan-monitor`)

- Configured via `modules/gateway-failover/default.nix` and `hosts/yirukou/networking/wans.nix`.
- Both WAN interfaces request DHCP leases with `UseRoutes = false`. The fallback adds `UseGateway = true`, so `systemd-networkd` owns its default route (metric 200) and restores it with every lease; the primary's default route (metric 100) belongs to `wan-monitor`.
- **Probing**: Every 2 s `wan-monitor` pings targets (`216.239.35.0`, `200.160.0.8`) using dedicated `/32` host routes bound through the primary gateway.
- **Route Ownership**: The primary default route is present only while the primary is healthy. It is withdrawn after four straight failed ticks, or at once when the address or lease is gone, and restored after two clean ticks. It is re-asserted every tick (`ip route replace default via <GW> dev <IFACE>`), so it recovers without anything having to observe a transition.
- **Conntrack Management**: `conntrack -F` is executed only when the primary default route is installed or withdrawn. A restart adopts the existing route and flushes nothing.

### 3.2 Tailscale UDP Generic Receive Offload (GRO)

- `tailscale-udp-gro.service` (configured via `yi.tailscale.udpGroInterfaces` in `modules/services/overlay/tailscale.nix`): Runs after `network-online.target` and before `tailscaled.service` to enable `rx-udp-gro-forwarding on` and `rx-gro-list off` across all WAN, LAN bridge, and physical interfaces (`enp7s0`, `enp6s0`, `br0`, `enp5s0`, `enp4s0`, `enp3s0`, `enp2s0`) for high-throughput WireGuard/Tailscale processing.

### 3.3 Kea DHCPv4 Server

- High-performance DHCP service (`services.kea.dhcp4`) serving both segments from `/var/lib/kea/dhcp4.leases`:
  - **Trusted LAN (`10.42.0.0/24`)**: Pool `10.42.0.100` – `10.42.0.250`, router `10.42.0.1`, DNS servers `10.42.0.1` and `10.42.0.2`.
  - **Untrusted VLAN (`10.42.42.0/24`)**: Pool `10.42.42.100` – `10.42.42.250`, router `10.42.42.1`, DNS server `10.42.42.1`.

______________________________________________________________________

## 4. Firewall, NAT & Kernel Hardening

### 4.1 Nftables Packet Filtering

- **Allowed Ingress Ports**:
  - `br0` (LAN): TCP `53` (DNS), `80` (HTTP), `443` (HTTPS), `853` (DoT/DoQ), `3443` (nginx DoH only), `24212` (SSH); UDP `53` (DNS), `67` (DHCP), `853` (DoT/DoQ).
  - `enp2s0.42` (Untrusted): TCP `53`, `853`, `3443`; UDP `53`, `67`, `853` (HTTP, HTTPS, and SSH are blocked).
  - `tailscale0`: TCP `24212` (SSH).
  - WANs (`enp7s0`, `enp6s0`): no interface-specific ports. Tailscale's UDP `41641` is admitted by the global `allowedUDPPorts` rule.
- **Bogon Filtering**: Raw prerouting chain drops 14 IPv4 bogon subnets (`0.0.0.0/8`, `10.0.0.0/8`, `100.64.0.0/10`, `127.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, etc.) entering WAN interfaces. No IPv6 bogon set is needed.
- **Forwarding & NAT**:
  - Outbound NAT44 masquerading on WANs for LAN, VLAN 42, and Tailscale traffic; no NAT66.
  - Input SNAT: `tailscale0` connections to `10.42.0.1` TCP `80`/`443` are rewritten to source `10.42.0.1`, so subnet-route Tailnet clients pass nginx's LAN-only allowlist.
  - Forwarding enabled between Tailscale and LAN subnet `10.42.0.0/24`.
  - LAN and VLAN 42 are isolated from each other across all forwarding traffic.
- **DNS Enforcement**: Explicit per-interface DNAT in `yirukou-dns` redirects TCP/UDP `53` on `br0`, `enp2s0.42`, and `tailscale0` to local AdGuard Home bind addresses (exempting MagicDNS and `br0`/`tailscale0` queries to yifuwuqi's secondary stub). Off-net TCP/UDP `853` (DoT/DoQ) and TCP/UDP `443` (DoH/DoH3) to public DNS resolver IPs (`publicDnsResolvers.ipv4`) are rejected with TCP RST / ICMP port-unreachable, with a narrow exception admitting `yifuwuqi` (`10.42.0.2`) to Quad9 TCP `853` for `dns-recovery` DoT failover.
- **IPv6 WAN policy**: IPv6 is dropped on both WANs in prerouting, input,
  output, and forwarding. No WAN RA, ND, or DHCPv6 handling remains, and no
  IPv6 traffic can enter or leave the edge.
- **Sinkhole Drop Table**: Static rules reject RFC 7534 AS112 `192.175.48.1`
  and `2620:4f:8000::1`. Both addresses are assigned on `br0`; the sinkhole
  prefix is unadvertised, so clients without an IPv6 route fail blocked AAAA
  answers locally.

### 4.2 Sysctl Routing Hardening

- `net.ipv4.ip_forward = 1`
- `net.ipv4.conf.all.forwarding = 1`
- `net.ipv6.conf.all.forwarding = 1` (Tailscale plus routing between LAN ULA segments)
- `net.core.default_qdisc = "fq_codel"` (Fair Queuing Controlled Delay bufferbloat prevention)
- `net.netfilter.nf_conntrack_max = 262144`
- `net.netfilter.nf_conntrack_tcp_timeout_established = 7440` (optimized from 5 days)
- `net.ipv4.conf.all.rp_filter = 2` (Loose reverse path filter for multi-WAN)
- `vm.swappiness = 10`

______________________________________________________________________

## 5. DNS & Reverse Proxy Services

### 5.1 Primary DNS Stack

- **AdGuard Home**: DNS binds an explicit address list (`::1`, both segment
  ULAs `fd75:c55f:6d19:1::1` and `fd75:c55f:6d19:2::1`, `127.0.0.1`,
  `10.42.0.1`, `10.42.42.1`, and the Tailscale IPv4 address); the `::`
  wildcard is gone, so no listener touches a WAN address. The Web UI remains
  IPv4 (`GOMEMLIMIT = 1024MiB`). Upstreams are `[::1]:5335` and
  `127.0.0.1:5335` (`fallback_dns = []`, `use_private_ptr_resolvers = true`,
  `upstream_timeout = 5s`, `serve_http3 = false`). Custom-IP blocking uses RFC
  7534 AS112 `192.175.48.1` and `2620:4f:8000::1`. ACME `reloadServices`
  restarts `adguardhome.service` on certificate renewal.
- **Unbound**: Listens on `127.0.0.1:5335` and `[::1]:5335`, with `do-ip6`
  kept on so the `::1` listener exists (`do-not-query-address: ::/0` keeps
  outbound iteration IPv4-only). Serves authoritative `.lan`/`.ts` `static`
  zones and reverse PTRs from `allAddresses.hostRecords`, mirrors the RFC 8806
  root zone, and uses host-local Valkey over `/run/redis/redis.sock` (`512mb`
  cap, `128m`/`256m` Unbound caches).
- **System resolver**: `::1` first, then `127.0.0.1`, guarded by shared
  `dns-recovery` probing both loopback families plus Unbound `:5335` with Quad9
  DoT fallback. DoT covers NSS lookups only: with no stub listener here,
  `/etc/resolv.conf` lists Quad9 itself during a fallback, so programs that read
  it directly query `:53` in plaintext. Kea DHCPv4 hands out
  `10.42.0.1, 10.42.0.2`; SLAAC RA RDNSS advertises both LAN ULAs (`fd75:c55f:6d19:1::1`, `fd75:c55f:6d19:1::2`).
- **Encrypted DNS**: Serves DoT, DoQ, and DoH on `dns.aset.love` (853, 3443, nginx `/dns-query` on 443). AGH DDR advertises DoH `:3443` and DoQ `:853` for `_dns.resolver.arpa`; DoT is omitted (no IP SANs). Manual DoT to `:853` still works. No DNR / Kea DHCPv6.

### 5.2 Nginx Ingress Reverse Proxy

- Wildcard ACME certificate for `*.aset.love` and `aset.love` via Cloudflare DNS-01 API challenge.
- Access control (`restrictedProxyConfig`): Allows only the trusted LAN (`10.42.0.0/24`, `fd75:c55f:6d19:1::/64`) and denies everything else, including direct requests to the Tailscale address `100.69.0.1`. Subnet-route Tailnet clients arrive SNAT'd as `10.42.0.1`.
- Virtual hosts proxied to `yifuwuqi` all terminate TLS here and forward to one local-ingress listener at `10.42.0.2:24120`, which routes on the preserved `Host` header to the loopback backends. Both proxy hops generate from each service's `proxy` annotation on its registry record (`modules/addresses/hosts.nix`): `docs`, `grafana`, `cockpit`, `search`, `cache`, `git`, `agent`, `companion`, `home`, `radarr`, `sonarr`, `lidarr`, `readarr`, `prowlarr`, `torrent-indexer`, `bazarr`, `jellyfin`, `jellyseerr`, `cast`, `qbittorrent`, `slskd`, `digarr`.
- Host-local virtual hosts:
  - `adguardhome.aset.love` $\\to$ Local AdGuard UI (:3333)
  - `dns.aset.love` $\\to$ Local AdGuard DoH (:3333/dns-query)
  - `goaccess.aset.love` $\\to$ Static HTML dashboard + WebSocket proxy (:7890)

______________________________________________________________________

## 6. Observability & Monitoring

- **Cockpit Bridge (`yi.cockpit.role = "bridge"`)**: Headless `cockpit-bridge` (no `cockpit.socket` or listening port), reachable over LAN PQ SSH via `https://cockpit.aset.love/=yirukou` on `yifuwuqi`. `yi` is unprivileged here (no `wheel`, no `sudo`), so the session has Limited access; logs are readable through `systemd-journal`.
- **Vector**: Ships systemd journal logs to central Loki on `yifuwuqi`.
- **GoAccess**: Ingests `/var/log/nginx/access.log`, serves real-time HTML report at `/var/lib/goaccess/index.html`, runs WebSocket daemon on port `7890`.
- **Prometheus Exporters**:
  - `node-exporter` (port 9100, systemd collectors enabled)
  - `systemd-exporter` (port 9558)
  - `smartctl-exporter` (port 9633, 60s scrape interval)
  - `nginx-exporter` (port 9113, status page enabled)
  - `adguard-exporter` (port 9617)
  - `unbound-exporter` (port 9167, connects via unix socket)

______________________________________________________________________

## 7. Key Source Files

- `hosts/yirukou/configuration.nix`
- `hosts/yirukou/services.nix`
- `hosts/yirukou/networking.nix`
- `hosts/yirukou/networking/bridge.nix`
- `hosts/yirukou/networking/dhcp.nix`
- `hosts/yirukou/networking/wans.nix`
- `hosts/yirukou/networking/firewall.nix`
- `hosts/yirukou/networking/untrusted.nix`
- `hosts/yirukou/networking/sysctl.nix`
- `hosts/yirukou/goaccess.nix`
- `modules/gateway-failover/default.nix`
- `modules/networking/sinkhole.nix`
- `modules/services/ingress/nginx/default.nix`
- `modules/services/ingress/nginx/edge.nix`
- `modules/services/dns/adguardhome.nix`
- `modules/services/dns/unbound.nix`
