# Expose yirukou to the Internet: replace the ISP ONT/router, WireGuard, and IPv6

Status: Proposed. Topology verified 2026-12-24. ISP uses PPPoE (username + password available); ZTE model identified as F6600P from DHCP option 125; user has two XPON ONUs (TP-Link XZ000-G7 bridge terminal and VSOL V2801SG bridge/router). Replacing the ZTE is the preferred path if the ISP accepts a customer ONU and the fallback uplink is independent.

## Objective

Replace the ZTE all-in-one ONT/router with the TP-Link XZ000-G7 and let yirukou run the PPPoE session with the ISP credentials, so yirukou holds the fixed public IPv4 (WireGuard without port-forward or DERP) and can request IPv6 prefix delegation.

## Current state (verified 2026-12-24)

- **Primary WAN** `enp7s0` (1 Gbps, Intel I226-V): `192.168.1.43/24` via DHCPv4 from the ISP router at `192.168.1.1` (ZTE, MAC `3c:f9:f0:a7:cc:b6`). DHCP option 125 identifies the model as **F6600P** (enterprise 3561, model string `F6600P`, device string `ZTE3ANNQ5206896`); the lease is infinite, i.e. a static reservation. The primary link goes to this ISP router.
- **ZTE role**: all-in-one device — it terminates the ISP fiber (PON/ONU) and routes/NATs. yirukou holds only the private address.
- **ISP WAN mode**: PPPoE, username and password held by the user (reported 2026-12-24; store via sops, never paste). The ZTE does the PPPoE dial today.
- **Public IPv4**: observed egress `168.196.90.45` (RedeBr Telecom, AS264111). It is a public, fixed address (user-confirmed) outside `100.64.0.0/10`, so no CGNAT, but it is NATed on the ZTE.
- **User ONU inventory** (reported 2026-12-24):
  - **TP-Link Aginet XZ000-G7** — 1-Port Gigabit XPON Terminal: 1 PON + 1 GE port, GPON/EPON dual mode with auto-detect, GPON SN and/or password entered at `192.168.1.1` (Basic > Internet or Advanced > Network > GPON setting), VLAN transparent/translation/trunk, OMCI + local WebGUI/Telnet. Operates in **bridge mode** (pure ONU terminal, no Wi-Fi).
  - **VSOL V2801SG** — XPON 1GE ONU: GPON/EPON dual mode with auto-detect, supports **bridge and router mode**, SN/Psw/Loid/Loid+Psw authentication, VLAN modes, L3 IPv4/IPv6 DHCP/PPPoE/static, NAT, WEB/TR069/Telnet/CLI. No Wi-Fi despite marketplace listing; 1 GE port.
- **Fallback WAN** `enp6s0` (100 Mbps): `192.168.8.117/24` via DHCPv4 from a GL.iNet router at `192.168.8.1` (MAC `94:83:c4:34:e8:16`, lease 12 h, acquired at boot). GL.iNet is alive at L2 and answers ICMP locally (RX counters rise when pinging it, though yirukou's bogon filter drops the replies), but **internet through the fallback fails**: pings via `enp6s0` to `1.1.1.1`, `8.8.8.8`, and `9.9.9.9` are 100% loss, and the interface has carried only ~150 RX packets since boot. `wan-monitor` logs since 2026-12-21 show no failover event, so the fallback has not been exercised. Likely its upstream is stale/disconnected; verify or repair before relying on it (or before bridging the ZTE if GL.iNet is fed by it).
- A TP-Link device (`0c:ef:15:50:db:5a`/`:59`) is visible as `192.168.1.2` on the ISP LAN and `10.42.42.42` on untrusted VLAN 42; role unknown.
- **No WireGuard anywhere.** Remote access is Tailscale (UDP 41641), plus cloudflared/playit on yifuwuqi. `hosts/yirukou/networking/firewall.nix` notes "nothing listens on 51820 (measured 2026-12-05: no wg interface, /proc/net/udp has no 0xCA6C)".
- **WAN firewall**: no interface-specific ports on either WAN; Tailscale UDP 41641 is admitted by the global `allowedUDPPorts` rule. Firewall WAN interface set, NAT, and IPv6 drops are keyed on `enp7s0`/`enp6s0` only.
- **IPv6 WAN is fully dropped** in prerouting, input, output and forwarding. In router mode the ZTE offered only a single WAN `/64` via RA, no DHCPv6-PD/IA_NA, so the LAN is ULA-only (`docs/src/networking/ipv6-ula-gua.md`, measured 2026-09-06).
- **Outage dependency**: if the GL.iNet fallback is fed by the ZTE LAN or ZTE Wi-Fi, both WANs depend on the ZTE; bridging or removing the ZTE would kill the fallback too. Confirm GL.iNet's uplink before cutover.
- **ZTE config extraction**: F6600P web UI path for a backup is Management & Diagnosis → System Management → Default Configuration Management → Default Configuration Backup (F6600/F6600P guide). The F6600P uses newer payload types (5/6), so generic ZTE tools may fail; `vevsvevs/zte-f6600p-exporter` targets F6600P (web login + optional Telnet `setmac show2` for `GPONSN`/`GPONPWD`/`MAC1`; offline decrypt of a WEB backup with its backup password). The trusted LAN currently cannot reach `192.168.1.1` because yirukou's WAN bogon filter drops replies from the private upstream LAN; extract from a laptop on the ZTE LAN/Wi-Fi, or add a narrow firewall exception on yirukou.
- **No PPPoE or VLAN WAN config exists** in the repo; yirukou's WAN is plain DHCPv4. No TCP MSS clamping exists (`nftables` has no `maxseg` rules); `yifuwuqi` already uses `tcp_mtu_probing = 2` and MTU 1492.

## Decisions

- **Target: replace the ZTE with the TP-Link XZ000-G7 in bridge mode and dial PPPoE from yirukou.** Fiber → XZ000-G7 → Ethernet → yirukou `enp7s0`; yirukou runs `services.pppd` with the ISP username/password, gets the fixed public IPv4; WireGuard listens on UDP 51820 with no port-forward, and IPv6 PD becomes possible over PPPoE.
- **Precondition: the ISP must accept a customer ONU.** The XZ000-G7 needs the same PON registration the ZTE uses (GPON SN and/or password, or EPON LOID/Mac, plus any VLAN/OMCI profile); some OLTs bind the service to the ZTE's serial/LOID and need an ISP support call to authorize the new ONU. Capture the ZTE's PON parameters before swapping anything.
- **Fallback ONU: VSOL V2801SG in bridge mode** (its router mode would leave double NAT and is not the target). Both ONUs have no Wi-Fi, so ZTE Wi-Fi consumers need another AP.
- **Keep the ZTE intact as rollback**: if the new ONU does not register or PPPoE does not come up, reconnect the fiber to the ZTE and revert the yirukou WAN config. Capture its PON/WAN/VLAN config first. Deploy and rollback of yirukou work over LAN `10.42.0.1`, so a broken WAN does not block recovery.
- **Do not change the fallback in the same step.** Primary moves to PPPoE while secondary stays DHCP on `enp6s0` only if GL.iNet has an independent uplink. If GL.iNet is fed by the ZTE, bridging/removing the ZTE kills the fallback too: accept a maintenance window with rollback ready, or first give the fallback an independent path. Failover also cannot work until `wan-monitor` handles `ppp0`.
- **If the ZTE supports bridge mode**, use the ZTE bridge trial first: it proves the yirukou PPPoE path (credentials, fixed IPv4, failover, IPv6 PD) without changing hardware, then repeat with the XZ000-G7.
- **PPPoE implementation surface** (verified in the repo and nixpkgs pppd module): `services.pppd.peers.<name>.config` writes `/etc/ppp/peers/<name>` and runs `pppd call <name>` as systemd unit `pppd-<name>`; the peer password must come from a sops-managed file (not world-readable); add `ppp`/`pppoe` kernel module support if not auto-loaded; `wan-monitor`/gateway-failover currently assumes a DHCPv4 address and router-option gateway on `enp7s0` and must use `ppp0` for source, peer gateway, probe routes, and default route; `modules/gateway-failover/test.nix` should cover the PPPoE path; firewall `wan_ifaces`, NAT, WAN input and IPv6 drops must include `ppp0`; PPPoE MTU 1492 needs TCP MSS clamping.
- Keep Tailscale as fallback until WireGuard is proven on a phone and a laptop.
- Leave the GL.iNet fallback untouched; change only the primary path.
- Do not enable LAN GUA until a usable delegated prefix (at least two `/64`s, preferably `/56`) is confirmed. If PPPoE delegates only a `/64`, keep LAN ULA-only.
- **Extract configuration via a ZTE backup, not UI scraping.** Read PON SN/password/LOID, VLAN, PPPoE, bridge toggle, and clients from the ZTE backup/decrypt path; keep decrypted output local (`0600`) because it contains every credential, and never commit it. The trusted LAN currently cannot reach `192.168.1.1` (bogon filter), so extract from a laptop on the ZTE LAN/Wi-Fi or after a narrow firewall exception.
- If the ISP refuses a customer ONU and ZTE bridge mode is locked, use the port-forward fallback: UDP 51820 → `192.168.1.43` on the ZTE. Direct WireGuard still works with the fixed IPv4; LAN IPv6 stays ULA-only.

## Phases

### 1. Recon and ISP authorization

- [ ] (User) Check the GL.iNet fallback's uplink and independently verify it has internet; record whether it depends on the ZTE.
- [ ] (User) From a device on the ZTE LAN/Wi-Fi, extract the ZTE configuration: model/firmware, PON mode and SN/password/LOID, VLAN/OMCI, PPPoE username, bridge/route toggle, admin login (`user` per the F6600P exporter default), and LAN/Wi-Fi clients. Keep decrypted backups local and `0600`.
- [ ] (AI) Review the redacted facts (no secrets) and confirm PON auth, VLAN, and bridge/ONU plan.
- [ ] (User) Inventory ZTE consumers (Wi-Fi, IPTV/VoIP, the TP-Link device at `192.168.1.2`) and confirm with the ISP whether the XZ000-G7 can be authorized (SN/LOID) and whether any WAN VLAN is required.
- [ ] (AI) Decide from that: ONU swap, ZTE bridge trial, or port-forward fallback.

### 2. Prepare the ONU and yirukou

- [ ] (User) Configure the TP-Link XZ000-G7 at `192.168.1.1` with the ZTE's GPON SN/password (or EPON registration), and any VLAN if required; confirm the PON LED locks before moving the fiber. Keep the VSOL V2801SG as alternative; if used, set it to bridge mode.
- [ ] (AI) Add `services.pppd` PPPoE on yirukou (`enp7s0`, optional VLAN) with the username in config and the password from sops.
- [ ] (AI) Adapt `wan-monitor`/gateway-failover to `ppp0`; add `ppp0` to the firewall WAN set, NAT, WAN input and IPv6 drops; add MSS clamping for 1492.
- [ ] (AI) Extend `modules/gateway-failover/test.nix` to cover the PPPoE primary path and run the existing VM checks.

### 3. Cutover to the customer ONU

- [ ] (User) Move the fiber to the XZ000-G7 (or VSOL in bridge mode), connect its LAN port to yirukou `enp7s0`, and keep the ZTE unpowered as rollback.
- [ ] (AI) Verify the fixed public IPv4 lands on yirukou via PPPoE, a direct WireGuard handshake works, fallback failover still works with the GL.iNet uplink, and IPv6 PD is delegated if available.
- [ ] (AI) If registration or connectivity fails, reconnect the ZTE and revert the yirukou WAN config.

### 4. WireGuard and IPv6 on the new path

- [ ] (AI) Add `networking.wireguard` on yirukou, listening UDP 51820 on the WAN interface; server key via sops (reference path only, never print).
- [ ] (AI) Build peer configs; verify a direct handshake (no DERP), LAN DNS/reachability from the peer, and Tailscale as fallback.
- [ ] (AI) If a prefix is delegated, configure DHCPv6-PD over `ppp0` and delegate to `br0` and VLAN 42; verify GUA reachability.

### 5. Fallback: keep the ZTE and port-forward

- [ ] (AI) If the ISP rejects the ONU and bridge mode is locked, add UDP 51820 on `enp7s0` and the WireGuard server on yirukou; keep the WAN IPv6 drop rules.
- [ ] (User) Port-forward UDP 51820 on the ZTE to `192.168.1.43`.
- [ ] (AI) Verify a direct handshake (no DERP), LAN DNS/reachability from the peer, and Tailscale as fallback.

## Rollout order

1. Recon (ZTE PON/VLAN capture) and ISP authorization.
1. Prepare the ONU and yirukou PPPoE/firewall/wan-monitor support.
1. Cutover to the TP-Link XZ000-G7 (VSOL as fallback ONU); WireGuard and IPv6 PD.
1. Port-forward fallback only if the ISP rejects a customer ONU and bridge mode is locked.

## Open questions

- What feeds the GL.iNet fallback (ZTE LAN port, ZTE Wi-Fi, 4G, other ISP), and does it currently carry internet independently?
- What is the ZTE F6600P firmware version, and does it offer a bridge/route toggle?
- What PON authentication does the ZTE use (GPON SN/password, EPON LOID/Mac) and can it be read from the ZTE UI?
- Does the ISP allow a customer ONU, or must the new ONU's SN/LOID be authorized by support?
- Is there a WAN VLAN tag (or OMCI service profile) the XZ000-G7 must carry?
- Does the ISP bind the fixed IPv4 to the PPPoE account or the line? (It should move with the PPPoE session.)
- Does RedeBr delegate an IPv6 prefix (at least `/56`) over PPPoE once yirukou is the WAN client?
- Is the ZTE's Wi-Fi in use (both ONUs have no Wi-Fi), and what is the TP-Link device at `192.168.1.2`?
- Should the ZTE be kept powered off as cold spare or returned?
