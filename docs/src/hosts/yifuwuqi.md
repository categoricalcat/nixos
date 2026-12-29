# Host Profile: yifuwuqi (Core Server & Service Host)

`yifuwuqi` is the primary monolith server, centralized database, monitoring hub, binary cache, media host, and AI inference node in the infrastructure.

______________________________________________________________________

## 1. System & Hardware Specifications

| Component               | Specification                                                                                              |
| ----------------------- | ---------------------------------------------------------------------------------------------------------- |
| **Role**                | Central Application Server, DB, Monitoring, AI, Media                                                      |
| **Architecture**        | `x86_64-linux` (AMD APU Platform)                                                                          |
| **GPU / Acceleration**  | Radeon 680M: 4 GiB reserved, 9.65 GiB GTT shared with Linux                                                |
| **Kernel & Boot**       | Linux kernel with `sd_mod`, `nft_masq` (`amdgpu` autoloaded via udev); systemd-boot (limit 15, timeout 1s) |
| **Filesystems**         | Ext4 root (`f4da9378-1ca6-4261-94c9-05446f4a89b5`), VFAT `/boot` (`E9B8-1C69`)                             |
| **Memory / Swap**       | 24 GiB DDR5, 19.3 GiB Linux-visible; zram only (`swappiness=180`, `page-cluster=0`)                        |
| **Power Profile**       | 24/7 server mode (`performance` governor, power management sleep disabled, weekly fstrim)                  |
| **Secrets Integration** | Sops-nix with PQ age identity (`/persist/keys/sops/age-pq.key`)                                            |

### 1.1 Power and Clocking Behavior (measured 2026-11-17)

- CPU runs `amd-pstate` active EPP: governor + EPP `performance`, boost enabled, active-core floor 1.1 GHz (`lowest_nonlinear`), rated max 4.94 GHz. Idle cores park at ~400 MHz — per-core frequency metrics reading 400 MHz on idle cores is normal, not throttling.
- Measured ceilings come from the chassis SMU power budget, not from NixOS: ~3.6 GHz all-core sustained, ~4.3 GHz single-core boost, and Radeon 680M sclk ~1.3 GHz under sustained llama.cpp inference — dpm level 2 (2400 MHz) never entered even with the CPU idle; ~7.4 tok/s on `gemma-4-12b`.
- Under combined CPU + GPU load the SMU arbitrates the single SoC envelope: 100%-busy cores get clamped to ~400 MHz for seconds while the iGPU draws its share (verified live: all-core stress concurrent with token generation). Platform power arbitration, not a cpufreq misconfiguration; no OS knob raises the envelope.
- `power_dpm_force_performance_level=high` was live A/B-tested and rejected: decode is UMA-bandwidth-bound (7.2 → 7.7 tok/s, within run noise) and cold prefill gains only ~1.5x (72-74 → 107 tok/s) while driving Tctl to 98 C with SMU throttle cycling — GPU bursts to 65 W exceed what the chassis cooler sustains. The SMU `auto` policy (sclk ~1.3 GHz, ~25 W, Tctl \<= 71 C, cold prefill ~73 tok/s) is the correct design point; no NixOS-side dpm forcing is warranted.

### 1.2 Memory protection

- Visible RAM is 19.3 GiB with zram-only swap. On 2026-12-21 an uncapped nix eval (RSS 9294 MiB) plus Hydra `nix-eval-jobs` drove MemAvailable and SwapFree to 0 and the host unclean-rebooted. `systemd-oomd` was running with empty `/etc/systemd/oomd.conf` and `ManagedOOMMemoryPressure=auto`, so it did not kill.
- `hosts/yifuwuqi/oom.nix` holds the whole policy. It enables oomd kill on `-.slice`, `system.slice`, and `user.slice` at a 60% memory-pressure limit. Swap kill stays off because zram with `swappiness=180` occupies swap during normal reclaim.
- Caps (`MemoryHigh`/`MemoryMax`): `nix-daemon` 8G/10G, `opencode` and `dsh` 3G/4G, `forgejo-runner-yifuwuqi` 9G/11G (bounds `nix-eval-jobs`'s 2 × 4608 MiB budget). `postgresql` and `llama-cpp` set `ManagedOOMPreference=avoid`.
- `MemoryMax` bounds RAM only: with `MemorySwapMax` unset a capped unit swaps into zram before its cgroup OOM-kills, so oomd is what stops a runaway. Client-side `nix eval` runs in its caller's cgroup, not under `nix-daemon`. Interactive Cursor/Grok sessions have no dedicated unit; `user.slice` oomd is their cover.

______________________________________________________________________

## 2. Network Topology & Interfaces

### Interface Assignments

| Interface    | Type     | Address / Subnet                         | Role                                                                                                             |
| ------------ | -------- | ---------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| `eno1`       | Physical | `10.42.0.2/24`, `fd75:c55f:6d19:1::2/64` | Primary dual-stack LAN interface (MTU 1492, DoT to `yirukou:853`, `Domains = ~.`)                                |
| `enp4s0`     | Physical | Dynamic DHCPv4 in `192.168.0.0/24`       | Secondary/Fallback uplink (`UseGateway = true` at metric 200, `UseRoutes = false`, `UseDNS = false`)             |
| `wlp2s0`     | Wireless | Disabled                                 | Wireless interface explicitly powered down (`ActivationPolicy = down`)                                           |
| `tailscale0` | Tunnel   | `100.69.0.6/32`                          | Tailscale subnet router for `192.168.0.1/32` (`exitNodeHost = null`, `acceptDns = false`, Tailscale SSH enabled) |

### Network Tuning & Sysctl

- **BBR Congestion Control**: `tcp_bbr` kernel module with `fq` queuing discipline.
- **Socket Buffer Ceiling**: 64 MiB max read/write buffers (`net.core.rmem_max = 67108864`, `net.core.wmem_max = 67108864`).
- **Nginx Tail Latency Optimization**: `net.ipv4.tcp_notsent_lowat = 16384` (16 KB bounded un-sent buffer).
- **Foreign Route Preservation**: `ManageForeignRoutes = false` in `modules/gateway-failover/default.nix` prevents `systemd-networkd` from stripping the `wan-monitor` routes whenever it reconfigures a link.
- **LAN-only IPv6**: `eno1` holds the static ULA `fd75:c55f:6d19:1::2/64` and
  sets `IPv6AcceptRA = "no"`, so no advertisement can install a default route
  or a second address. There is no global address and no IPv6 egress; IPv6 is
  used only for host-to-host and host-to-service traffic on the LAN. `enp4s0`
  and `wlp2s0` remain IPv6-disabled, and temporary/privacy addresses are off.
  Why the ISP GUA is unused: [IPv6 ULA vs GUA](../networking/ipv6-ula-gua.md).
- **Per-interface DNS & secondary stub**: `systemd-resolved` runs with
  `Cache = "no"`, `DNSStubListener = "yes"`, and `DNSStubListenerExtra` bound to
  `::1`, `fd75:c55f:6d19:1::2`, `127.0.0.1`, `10.42.0.2`, and `100.69.0.6`.
  `eno1` is the host's only resolver path: it carries `Domains = ~.` and points
  at `yirukou`'s AdGuard DoT listener (`fd75:c55f:6d19:1::1`, `10.42.0.1` on
  `:853`) under the `dns.aset.love` name with `DNSOverTLS = "yes"`. The other
  two paths are deliberately closed — `enp4s0` sets `UseDNS = false` so the
  fallback uplink cannot inject its router as a resolver, `tailscale0` runs with
  `acceptDns = false` so MagicDNS adds no second `~.` link, and
  `FallbackDNS = []` clears the compiled-in public list. A lost `eno1` therefore
  leaves no resolver at all rather than a silent plaintext one, which is the
  visible failure. Queries from the host and from LAN/Tailscale clients using
  `yifuwuqi` as secondary DNS cross that single encrypted hop; containers still
  DNAT to the local stub on `10.42.0.2:53`, which then forwards over the same
  hop rather than locally. `resolved` keeps `Cache = "no"`, so nothing is
  buffered in RAM or written to disk.
- **Container Isolation Firewall**: Strict nftables rules permitting container subnets (`10.88.0.0/16`, `172.17-18.0.0/16`, `10.89.0.0/24`) to reach host DNS (`10.42.0.2` `systemd-resolved` stub and local `aardvark-dns` bridge gateways) and specific service APIs (Lidarr 24686, SearXNG 24888) while dropping all forwarding to private subnets, redirecting any non-local TCP/UDP `53` container query to `10.42.0.2:53` (`yifuwuqi-dns`), and rejecting off-net container DoT/DoQ (`853`) and DoH (`443` to `publicDnsResolvers.ipv4`).
- **Tailscale UDP GRO**: `tailscale-udp-gro.service` sets
  `rx-udp-gro-forwarding on rx-gro-list off` on `eno1` and `enp4s0` at boot,
  which tailscaled asks for once the host forwards tunnel traffic.
- **Fallback Uplink Subnet Route**: `enp4s0` is the only tailnet foothold in
  `192.168.0.0/24`, so this host advertises `192.168.0.1/32` (that link's
  router) to the tailnet, making its admin UI reachable from tailnet devices
  that accept routes. tailscaled masquerades subnet-route traffic to the
  `enp4s0` address
  ([Tailscale subnet forwarding](../networking/tailscale-subnet-forwarding.md)).

______________________________________________________________________

## 3. Storage, Databases & File Sharing

```text
┌─────────────────────────────────────────────────────────────┐
│                    yifuwuqi Data Storage                    │
├──────────────────────────────┬──────────────────────────────┤
│ PostgreSQL 18 (Socket / VPN) │ databases: forgejo, grafana, │
│                              │ authelia, digarr             │
├──────────────────────────────┼──────────────────────────────┤
│ Valkey (Redis fork)          │ DB 1: SearXNG rate limiter   │
├──────────────────────────────┼──────────────────────────────┤
│ NFSv4.2 Server (tailscale0)  │ /srv/shares/share            │
│                              │ /home/yi/the.files           │
├──────────────────────────────┼──────────────────────────────┤
│ WebDAV (dufs)                │ /srv/shares                  │
└──────────────────────────────┴──────────────────────────────┘
```

### 3.1 PostgreSQL 18 Server

- High-performance database server (`services.postgresql`) bound to unix socket and local/VPN networks.
- Databases provisioned: `forgejo`, `grafana`, `authelia`, `digarr` (via `postgresql.nix`). Superuser `yi` provisioned with full ownership.

### 3.2 Valkey In-Memory Key-Value Store

- Bound to `127.0.0.1` only; consumers use the unix socket `/run/redis/redis.sock`.
- Memory limit: 512 MB with `allkeys-lru` eviction policy.
- **DB 1**: Rate limiting backend for SearXNG. Unbound's L2 cache is the valkey on `yirukou`, not this one.
- **DB 2**: Persistent session store for Authelia.

### 3.3 NFSv4.2 File Server

- Configured in `modules/services/files/nfs/server.nix` (bound to `100.69.0.6:2049` on `tailscale0` only):
  - `/share` $\\to$ `/srv/shares/share` (`all_squash` to `yi:yi`, `0775`)
  - `/the.files` $\\to$ `/home/yi/the.files` (`all_squash` to `yi:yi`)

______________________________________________________________________

## 4. Binary Cache & CI/CD Pipeline

### 4.1 Signed Binary Cache (`Harmonia`)

- **Isolated Harmonia Cache (`nix-cache.aset.love`)**: Binds `127.0.0.1:24209` behind `yifuwuqi` local ingress (read-only, LAN/tailnet-restricted). Serves only CI-approved closures indexed by `ci-bridge publish` into `/var/lib/nix-cache/db.sqlite` and signed with `keys/nix-cache-signing` (`secrets/keys/nix-cache.pub`). `nix-cache-init.service` ensures the schema exists on cold boot, and `modules/services/ci/nix-cache.nix` retains `keep-outputs` and `keep-derivations` for `vulnix`.

### 4.2 Git Forge & Actions Runners

- **Forgejo (`forgejo.aset.love`)**: Binds `127.0.0.1:24200` behind the local ingress, PostgreSQL backend, Git LFS, repository mirroring, Forgejo Actions enabled (12h task timeout).
- **Forgejo Actions Runner (`forgejo-runner-yifuwuqi`)**: Native host runner (`native:host` label) under `nix-builder` user. Runs audits (`flake-checker`, `trivy`), matrix CI (`ci-bridge eval`/`build`/`publish` offloading over `ssh-ng` to `yitaishi` with 2-slot local fallback), manual CD (`ci/deploy.sh`), and auto-maintenance (`bwrap` sandbox).
- **Distributed Builder**: Pinned host keys in `secrets/keys.nix`, accepts up to 2 concurrent Nix build jobs.

______________________________________________________________________

## 5. AI & Local Inference Pipeline

```text
┌─────────────────────────────────────────────────────────────┐
│                   AI Inference & Search                     │
├──────────────────────────────┬──────────────────────────────┤
│ llama.cpp Router (Vulkan)    │ Qwen3.5-9B + Starry Ocean    │
│ (Radeon 680M APU)            │ port 11436, 64k context      │
├──────────────────────────────┼──────────────────────────────┤
│ SillyTavern Web UI           │ port 24000, hardened systemd │
├──────────────────────────────┼──────────────────────────────┤
│ SearXNG (Tor SOCKS5)         │ port 24888, "yi search"      │
├──────────────────────────────┼──────────────────────────────┤
│ Firecrawl (5 Containers)     │ port 24002, SearXNG search   │
├──────────────────────────────┼──────────────────────────────┤
│ Opencode Server              │ port 24010, agent daemon     │
├──────────────────────────────┼──────────────────────────────┤
│ DeepSeek Harness             │ port 24011, web UI           │
└──────────────────────────────┴──────────────────────────────┘
```

- **Vulkan llama-cpp Router (`llama-cpp-node`)**: Runs `llama-server` in router mode (`--models-preset` + `--models-max 1`) with Vulkan acceleration (`vulkanSupport = true`) on `127.0.0.1:11436`.
  - **`qwen3.5-9b`** (uncensored Qwen3.5 9B Ultra-Uncensored-Heretic, `Q6_K`, 65,536 tokens, tools and thinking) and **`starry-ocean-12b-uncensored`** (`i1-Q6_K`, 32,768 tokens, no tools or thinking) share one slot. Both use FlashAttention, Q8 KV, a 512 MiB saved prompt cache and five-minute idle unload. Switching models evicts the resident one. Smaller weights and uncensored alternatives are [opt-in comparisons](../services/ai-rocm.md#opt-in-comparisons).
  - OpenCode `build`/`plan` and DSH default to local Qwen3.5. Select workstation Qwen4 for fast large jobs, or Muse Glimmer 1.5 for harder agentic/coding work when its slower dense decode is acceptable. One 43,342-token local prompt took 510 seconds to process on December 18, 2026.
- **SillyTavern Companion UI**: Port 24000 (`sillytavern.aset.love`), runs under dedicated user `sillytavern` with strict systemd hardening (`StateDirectoryMode = "0700"`, `UMask = "0077"`, `minLogLevel = 1`), depends on `llama-cpp.service`, and declares `config.yaml` (`pkgs.formats.yaml`) + an idempotent `settings.json` overlay from `models.nix` and `hosts.nix` (`starry-ocean-12b-uncensored` default, plus `yifuwuqi` `qwen3.5-9b` and `yitaishi` `cyrogen-vesper-31b-uncensored` / `qwen4-35b-a3b` / `muse-glimmer-1.5` profiles and matching `(pt-BR)` profiles, `noobai` `sdcpp` backend).
- **SearXNG Privacy Metasearch**: Port 24888 (`searxng.aset.love`), routes default outgoing search queries through Tor SOCKS5 proxy (`127.0.0.1:9050`) with a selective `direct` clearnet network for Chinese-capable & rate-limited academic engines (`360search`, `bing`, `openalex`, `crossref`, `chinaxiv`, `scidb`, `sina`, `360 news`, `thepaper`, `wallstreetcn`, `cctv news`, `baidu kaifa`, `csdn`, `juejin`, `v2ex`, `youdao`, `360search videos`, `quark images`, `sogou images`; Tor-working engines `wikisource`, `zenodo`, and CN media engines stay on Tor), uses Valkey DB 1 for rate limiting, generates ephemeral 32-byte secret on startup.
- **Firecrawl Web Scraper**: 5-container Podman topology (`firecrawl-redis`, `firecrawl-postgres`, `firecrawl-rabbitmq`, `firecrawl-playwright`, `firecrawl`), integrated with local SearXNG as search provider.
- **Opencode Daemon**: Sole gang OpenCode orchestrator (`ai-orchestrator-placement` contract), running as `yi:yi` on loopback `127.0.0.1:24010` (`opencode.aset.love`) behind Authelia and the local ingress (`passwords/opencode` Basic auth; `tokens/deepseek` `0400 yi:yi`). Exposes `yi`'s profile and `/run/current-system/sw` (`ai-ssh`, `nix`), pins auxiliary `title`/`summary` (`#fast`, thinking off) and `explore` (`steps = 4`) calls to local `qwen3.5-9b`, and provides `light` (`steps = 4`, light-work-only on the ~8.5 tok/s APU; heavy or concurrent subagents stall waiting on `--parallel 1`) and `heavy` (Qwen4-35B-A3B, heavy reasoning on `yitaishi`) cross-GPU subagents. `yitaishi/muse-glimmer-1.5` is also selectable for harder agentic/coding jobs; the local models are all uncensored, while the explicit-choice DeepSeek route stays censored.
- **DeepSeek Harness**: Sole gang DSH orchestrator (`dsh.service` as `yi:yi` on loopback `127.0.0.1:24011`, `dsh.aset.love`), gated behind Authelia plus `X-DSH-Ingress-Token` (`dsh-ingress-credential.service`), pinning `session-title-llm` to `local/qwen3.5-9b` and enabling cross-GPU `subagent` model selection across `local/qwen3.5-9b`, `yitaishi/qwen4-35b-a3b` and `yitaishi/muse-glimmer-1.5`. `deepseek-official` (`deepseek-flash`, `deepseek-v4-pro`) is selectable from `tokens/deepseek`; new sessions still start on local Qwen3.5.

______________________________________________________________________

## 6. Media & Arr Stack

Running in a secure hybrid arrangement: network-isolated containers share a ProtonVPN namespace, while management services run natively on host.

- **VPN Network Namespace (Gluetun)**: OCI container running ProtonVPN WireGuard tunnel.
  - **qBittorrent**: Web UI on port `8080` inside Gluetun namespace, published on the host as `24080`.
  - **Slskd**: Soulseek daemon (web `24530` inside the namespace and on the host).
  - **FlareSolverr**: listens on `8191` inside Gluetun, published on the host as `24191`.
  - **Torrent-Indexer**: `24181` inside Gluetun and on the host.
  - **BitMagnet**: local DHT crawler (`3333` inside Gluetun, published loopback-only as `24333`; `HTTP_SERVER_OPTIONS=torznab`, `TMDB_ENABLED=false`, `CLASSIFIER_DELETE_XXX=true`) backed by an air-gapped (`--network=none`) `bitmagnet-db` PostgreSQL 18 sidecar over `/run/bitmagnet-pg` with daily `bitmagnet-prune.timer` (3 GiB cap).
- **Native Host Media Daemons**:
  - Radarr (port 24878), Sonarr (port 24989), Lidarr (port 24686), Readarr (port 24787), Bazarr (port 24767), Prowlarr (port 24696).
  - Soularr (`soularr.timer`, every 5m): polls Lidarr and host-published `slskd` over `127.0.0.1` for Soulseek music downloads.
  - Jellyfin Media Server (`127.0.0.1:24096`, declarative `network.xml` + `jellyfin-reconcile.service` with Radeon 680M VA-API / Vulkan `libplacebo` BT.2390 tone-mapping and loopback `/metrics`), Jellyseerr / Seerr (port 24055).
  - Pinepods podcast catcher (port 24085, `pinepods.aset.love`): subscribes to external RSS feeds and downloads episodes to `/persist/media/podcasts`. Nothing is published.
  - Digarr music discovery (`127.0.0.1:24086`, `digarr.aset.love`): native Bun service backed by PostgreSQL 18 (`/run/postgresql` peer auth, daily `postgresqlBackup`), Authelia SSO (`X-Forwarded-User`), and `digarr-reconcile.service` converging loopback Lidarr, local `llama-cpp` (`qwen3.5-9b`, thinking off, 600s timeout), Jellyfin (`yi` + `Music` library + playlist target), and linked `slskd` (`/persist/media/downloads/soulseek`).
  - Recyclarr declarative quality profile sync.

______________________________________________________________________

## 7. Monitoring & Central Observability

- **Prometheus**: Port 24090, 30-day retention, 15-second scrape intervals, dynamic scrape job generation for all gang exporters.
- **Grafana**: Unix socket `/run/grafana/grafana.sock` (`grafana.aset.love`), PostgreSQL backend, Authelia header login (`auth.proxy` isolated via `0660 grafana:nginx` socket), declarative Nix-provisioned dashboards (Systemd Units, Fail2ban, Prometheus, Loki, Grafana, Postgres, Valkey, AdGuard, Unbound, Arr & Media Stack).
- **Loki**: Port 24100, TSDB schema v13, 7-day retention period.
- **Vector**: Ships host journald logs directly to local Loki.
- **Exporters Running**:
  - `node-exporter` (9100), `systemd-exporter` (9558), `smartctl-exporter` (9633)
  - `postgres-exporter` (9187), `redis-exporter` (9121, Valkey unix socket)
  - `fail2ban-exporter` (9191)

______________________________________________________________________

## 8. General Administration & Hosted Services

- **Homepage Dashboard**: Port 24082 (`homepage.aset.love`), 5-column layout with ping health checks and resource widgets.
- **Authelia**: Port 24140 (`authelia.aset.love`), the one login behind every gated vhost; see [Hosted Services](../services/hosted-services.md#29-authelia-modulesservicesauthelianix).
- **Cockpit**: Port 24091 (`cockpit.aset.love`), server admin web console with plugins `cockpit-podman`, `cockpit-files`, `cockpit-dockermanager`, `cockpit-machines`, `cockpit-zfs`.
- **Cloudflared**: OCI container connecting Cloudflare Tunnel to remote endpoints.
- **Secondary DNS Stub (`systemd-resolved`)**: Listens on explicit host addresses (`::1`, `fd75:c55f:6d19:1::2`, `127.0.0.1`, `10.42.0.2`, `100.69.0.6` via `DNSStubListenerExtra`, leaving container bridge gateways to `aardvark-dns`) with `Cache = "no"`, forwarding every query over DoT to `yirukou` on `eno1` only.
- **Service Sandboxing**: Loki, Vector, opencode, dsh, SillyTavern, Seerr,
  `llama-cpp`, and `llama-cpp-idle-unload` adopt the `systemdHardening`
  baseline from [`modules/hardening`](../../../modules/hardening/default.nix), whose per-unit exception inventory
  the [`hardening-baseline`](../../../modules/hardening/contract.nix) contract enforces; Cockpit is
  exempt and carries a partial set. PostgreSQL, Loki, and
  `llama-cpp-idle-unload` add loopback `IPAddressAllow`. Documented
  exceptions: Loki keeps `AF_NETLINK`
  (Go interface autodetect); `llama-cpp` drops `PrivateDevices` with
  `DeviceAllow = [ "char-drm rwm" ]` for Vulkan GPU access; SillyTavern and
  Seerr drop `MemoryDenyWriteExecute` and allow `@chown` (Node.js JIT and fs
  layer); opencode and dsh drop `SystemCallFilter` and `ProtectHome` (the agent
  runs arbitrary user commands; seccomp kills with `SIGSYS`, so bwrap and
  `@chown` children would die rather than see `EPERM`), and dsh also drops
  `ProtectKernelTunables`/`ProtectKernelLogs` and uses `ProtectHostname=private`
  (their `/proc` overmounts stop bwrap from mounting procfs); Cockpit keeps
  setuid `cockpit-session`
  (no `NoNewPrivileges`/`RestrictSUIDSGID`). Scores (`systemd-analyze security`):
  llama-cpp-idle-unload 1.2, loki 1.4, vector 1.4, seerr/sillytavern 1.5,
  llama-cpp 1.7, opencode 2.6, cockpit 4.9.

______________________________________________________________________

## 9. Key Source Files

- `hosts/yifuwuqi/configuration.nix`
- `hosts/yifuwuqi/services.nix`
- `hosts/yifuwuqi/networking.nix`
- `hosts/yifuwuqi/networking/firewall.nix`
- `hosts/yifuwuqi/networking/sysctl.nix`
- `hosts/yifuwuqi/networking/interfaces/eno1.nix`
- `hosts/yifuwuqi/networking/interfaces/enp4s0.nix`
- `modules/services/ci/nix-cache.nix`
- `modules/services/ci/forgejo.nix`
- `modules/services/ai/llama-cpp.nix`
- `modules/services/ai/sillytavern/`
- `packages/sillytavern/`
- `modules/services/ai/searxng/`
- `modules/services/ai/firecrawl.nix`
- `modules/services/observe/monitoring/prometheus.nix`
- `modules/services/observe/monitoring/grafana.nix`
- `modules/services/observe/monitoring/loki.nix`
