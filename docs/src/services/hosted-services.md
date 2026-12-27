# Hosted Services

The monolith server (`yifuwuqi`) runs several central web applications, management tools, and background daemons for the infrastructure.

All services are configured in `modules/services/` and enabled selectively via `hosts/yifuwuqi/services.nix`. Importing a service module does not enable it; the host also sets its enable flag there. Most services are internal-only, bound to loopback (`127.0.0.1`) and fronted by the `yifuwuqi` local ingress (`modules/services/ingress/nginx/local-ingress.nix`), a single nginx listener on the LAN address that routes each domain to its backend. `yirukou`'s Nginx reverse proxy terminates TLS and forwards every domain to that ingress. A few services that cannot bind loopback (jellyseerr, homepage) keep the LAN address and are fronted there too.

Logins: Authelia is the one login in front of every browser-facing service ([the gate](dns-and-proxy.md#221-authelia-gate-forward-auth)). Services drop their own login wherever they can: the \*arr apps, Bazarr, slskd, Digarr and Grafana have none, and OpenCode's password is presented by the ingress. The remaining exceptions are named. Cockpit logs into OS accounts (PAM), Forgejo and Seerr keep their own login behind the gate, and Jellyfin, Pinepods, and WebDAV (`dufs`) stay outside it for their native clients.

______________________________________________________________________

## 1. Services Directory (generated)

This directory renders every registry service entry from
`modules/addresses.nix` (`docs/src/generated/services.md`, flake package
`docs-generated`; the `docs-registry-sync` check blocks drift). Narrative,
backends, and implementation detail for each service follow in section 2.

{{#include ../generated/services.md}}

______________________________________________________________________

## 2. Service Architecture & Implementation Details

### 2.1 Homepage Dashboard (`modules/services/observe/homepage/`)

- **Web UI**: Served at `http://10.42.0.2:24082` (LAN; homepage has no loopback bind option) and proxied to `https://homepage.aset.love` via the local ingress.
- **Theme**: Yimoka dark palette derived from `modules/theme.yaml` (`theme.nix`, `theme.css`) with frosted-glass cards (`cardBlur = "md"`, `headerStyle = "boxed"`, `cardStyle = "hairline"`) over the Stylix wallpaper (`modules/desktop/wallpaper.jpg`, re-encoded to WebP at build time and served from `/images/wallpaper.webp`).
- **Health Checks**: Per-service `siteMonitor` HTTP probes against each local TCP backend (`127.0.0.1:<port>` or `10.42.0.2:<port>` for LAN-bound backends), falling back to the public HTTPS URL for services without a local TCP port (Grafana's Unix socket, plus `yirukou`'s AdGuard Home and GoAccess).
- **Layout Architecture**: Balanced mixed grid (`Media` 3-col row, `Infrastructure` 4-col row, `Arr Stack` 3-col row, and `Monitoring` / `Network` as 2 side-by-side columns):
  1. **Media**: Jellyfin, Jellyseerr, Pinepods (`pinepods.aset.love`, podcast catcher).
  1. **Infrastructure**: Cockpit (with File browser), Forgejo, Opencode Agent, DeepSeek Harness, SillyTavern, Docs, WebDAV, Authelia.
  1. **Arr Stack**: Sonarr, Radarr, Lidarr, Readarr, Bazarr, Prowlarr, Torrent Indexer, qBittorrent, Soulseek (`slskd`), Digarr (`digarr.aset.love`).
  1. **Monitoring**: Grafana (`grafana.aset.love`), GoAccess (`goaccess.aset.love`).
  1. **Network**: AdGuard Home, SearXNG.
- **Widgets**: Real-time CPU, RAM, root filesystem disk, and uptime monitors, an integrated SearXNG search bar, and a live clock.

### 2.2 SearXNG ("yi search") (`modules/services/ai/searxng/`)

- **Web UI**: Binds all interfaces (`0.0.0.0:24888`, not loopback — the Firecrawl container reaches it via `host.containers.internal`) and is proxied to `https://searxng.aset.love` through the local ingress. The firewall scopes the exposure: `eno1` admits only declared ports plus the `yirukou` gateway (which reaches the local ingress and Loki, not SearXNG directly), `tailscale0` only SSH, DNS, and NFSv4.2 (`2049`), and an explicit input rule admits the application-container subnets to the SearXNG port.
- **Tor Proxy Routing**: Outbound search queries round-robin across 4 dummy-credential SOCKS5 endpoints (`socks5h://pool{1..4}:x@127.0.0.1:9050`), using Tor's default `IsolateSOCKSAuth` for 4 independent exit circuits. `services.tor` caps `CircuitBuildTimeout` at `10s`, `MaxCircuitDirtiness` at `180s`, and `SocksTimeout` at `30s`. `brave`, `brave.news`, `duckduckgo`, and `duckduckgo news` each use a dedicated network with 3 retries on HTTP `403`/`429` (plus `202` for DuckDuckGo CAPTCHA challenges) to rotate across all 4 exit circuits, and `ban_time_on_fail = 0` prevents a single stalled exit from suspending an engine across fresh circuits. A named `direct` network (`proxies = { }`) bypasses Tor selectively for Chinese-capable engines whose endpoints time out or return empty bodies over Tor, leaving every other Western engine and Tor-working Chinese media engine on Tor.
- **Engines Enabled**: Upstream defaults (Brave, DuckDuckGo, Bing News, Wikinews, etc.) plus Google Scholar (`gs`) and arXiv (`ar`), with `duckduckgo` (omitting redundant explicit `Content-Type` header so `curl_cffi` keeps standard `Content-Length` -> `Content-Type` order and avoids HTTP `202` CAPTCHAs), `duckduckgo_extra` (removing hardcoded 2s `fetch_vqd` timeout), `bing_news` (guarding empty HTTP 200 bodies), and `json_engine` (guarding JSON `null` `results_query` values against `TypeError`) patched in Nix. Free, non-API-key Chinese & CN-strong engines with verified burst stability are enabled directly in their upstream categories (no opt-in category; `zh` is a language parameter): via `direct`, `360search` (`general`, `timeout = 8.0`, `weight = 0.5`), `openalex` + `crossref` + `chinaxiv` (`science`/`scientific publications`), `scidb` (`science`), `sina` (`tp=news` + `{time_range}`) + `cctv news` (`datepid` `{time_range}`) + `360 news` + `thepaper` + `wallstreetcn` (`news`; the latter three have no server-side time filter), `baidu kaifa` + `csdn` + `juejin` (`it`), `v2ex` (`it`/`q&a`), `youdao` (`dictionaries`), `360search videos` (`videos`), and `quark images`/`sogou images` (`images`); over Tor, `wikisource` (`general`/`wikimedia`), `zenodo` (`science`/`scientific publications`), `baidu images` (`images`), and `sogou videos`/`bilibili`/`acfun`/`iqiyi` (`videos`). Google web/news/CSE, Reuters (HTTP 401), Radio Browser (unproxied DNS during `init()`), Wikidata (HTTP 403), Baidu general (CAPTCHA redirect even direct), Sogou general (CAPTCHA + `curl_cffi` `resp.next_request` crash), Sogou WeChat (empty/parse fail), Quark/Shenma general (X5SEC burst CAPTCHA), and `bing` web (100% deduped against DuckDuckGo in merged runs; still runs on explicit `!bi`/`engines=bing` selection, keeping the patched CJK auto-locale path) stay disabled; Mojeek, Startpage, Ahmia, Torch, and ChinaSo (IP block + privacy issue #4694) stay inactive.
- **Ephemeral Secret Generation**: `searx-secret-init.service` automatically generates a cryptographically random 32-byte hex secret key on boot into `/run/searx-secret/env` mode `0440`.
- **Startup Coordination**: `using_tor_proxy` is intentionally left unset so `searx.service` (`Type=simple`) starts after `network-online.target`, `tor.service`, and `redis.service` without blocking `multi-user.target` on an external Tor circuit probe.

### 2.3 Valkey Datastore (`modules/services/valkey.nix`)

- **Service**: In-memory Redis-compatible key-value store. Runs on **both** `yifuwuqi` and `yirukou`, bound to `127.0.0.1` only; every consumer is host-local and connects over the unix socket `/run/redis/redis.sock`. Nothing reaches it across the LAN.
- **Memory Management**: `allkeys-lru` eviction, sized in `modules/addresses/hosts.nix` (`services.valkey.maxMemory`) — 1 GB on `yirukou` (primary resolver), 512 MB on `yifuwuqi`.
- **Multi-Tenant Usage**:
  - **DB 0**: L2 DNS cache for Unbound on `yirukou`. Not shared between hosts — see [Unbound Architecture](../networking/unbound-integration.md) for why cachedb must not cross a link.
  - **DB 1**: Rate limiting token bucket storage for SearXNG (`yifuwuqi` only), over the same unix socket.
  - **DB 2**: Persistent session store for Authelia (`yifuwuqi` only), over the same unix socket.

### 2.4 Firecrawl Web Scraper Stack (`modules/services/ai/firecrawl.nix`)

Runs 5 coordinated OCI containers under Podman across two network segments:

- **Networks**: `firecrawl_net` (egress) and `firecrawl_internal` (isolated internal bridge).
- **Containers**:
  1. `firecrawl-redis`: Transient queue storage.
  1. `firecrawl-postgres`: Relational data store (`nuq-postgres`).
  1. `firecrawl-rabbitmq`: Message broker for scraping job queues.
  1. `firecrawl-playwright`: Headless browser automation service (`MAX_CONCURRENT_PAGES = 10`).
  1. `firecrawl`: Core API daemon, integrated directly with local SearXNG as its search provider. Published on `127.0.0.1:24002` only — podman forwards published ports by DNAT and the host firewall accepts every DNAT'd connection, so the per-interface allowlists never cover a published port and the publish address itself carries the loopback restriction. Runs a single NuQ worker (`NUQ_WORKER_COUNT = 1`): `/v2/scrape` and `/v2/map` run inside the API process, the workers serve only the crawl and batch endpoints, and one worker keeps those alive one job at a time while freeing ~970 MiB against the default five.

### 2.5 SillyTavern Companion UI (`modules/services/ai/sillytavern/default.nix`)

- **Web UI**: Bound to loopback (`listen = false`, `whitelistMode = false`) behind the local ingress and proxied to `https://sillytavern.aset.love` with `hostWhitelist` pinned to `sillytavern.aset.love` and `minLogLevel = 1` (`INFO`) to keep prompt/reply debug payloads out of journald/Loki.
- **Security Context**: Dedicated non-root user `sillytavern` with strict systemd filesystem isolation (`ProtectSystem = strict`, `ProtectHome = true`, `PrivateDevices = true`, `PrivateTmp = true`, `StateDirectoryMode = "0700"`, `UMask = "0077"`, `0700` data dir, `0600` config/settings).
- **Inference Integration**: Ordered after the local `llama-cpp.service` Vulkan router; a `pkgs.formats.yaml` `config.yaml` + an idempotent startup `settings.json` overlay derived from `models.nix` and `hosts.nix` provision the five English LLM Connection Manager profiles (`yifuwuqi / qwen3.5-9b`, `yifuwuqi / starry-ocean-12b-uncensored` default at `http://127.0.0.1:11436/v1`, `yitaishi / cyrogen-vesper-31b-uncensored`, `yitaishi / qwen4-35b-a3b` and `yitaishi / muse-glimmer-1.5` at `http://100.69.0.4:11436/v1`, `media_inlining = false`) plus matching `(pt-BR)` profiles, and `yitaishi` `sdcpp` (`http://100.69.0.4:11437`, `noobai`).

### 2.6 Cockpit System Manager (`modules/services/observe/cockpit.nix`)

- **Web UI**: Port `24091` (`https://cockpit.aset.love`), with the file manager at `https://cockpit.aset.love/files` and direct remote login to `yirukou` at `https://cockpit.aset.love/=yirukou`.
- **Configuration**: Configured with `WebService.AllowUnencrypted = true`, `WebService.LoginTo = true`, `ProtocolHeader = "X-Forwarded-Proto"`, and `ForwardedForHeader = "X-Forwarded-For"` to work behind Nginx TLS termination (`longTimeouts` and `proxy_buffering off` in `modules/services/ingress/nginx/proxy-vhosts.nix`), with explicit origin allowlisting across LAN, local hostname, and FQDN. Includes `pkgs.sysstat` for historical performance graphing. The Kernel dump page is hidden (`/etc/xdg/cockpit/kdump.override.json`, matching `XDG_CONFIG_DIRS=/etc/xdg:...`): NixOS `kexec` is for fast reboot, not Fedora's `kdump.service`, and that page only shows a false "install kexec-tools" alert. `services.realmd` stays intentionally disabled (no Active Directory / FreeIPA domain; the Overview card's disabled "Join domain" tooltip is benign).
- **Remote Bridge (`yirukou`)**: `yirukou` imports `modules/services/observe/cockpit.nix` with `yi.cockpit.role = "bridge"`, providing `python3`, `cockpit-bridge`, `/etc/cockpit/share`, and the `kdump` override with zero listening sockets or ports. `yifuwuqi`'s Cockpit 372 `LoginTo` path invokes `cockpit.beiboot` over system OpenSSH (`10.42.0.1:24212`, PQ host key pinned in `/etc/ssh/ssh_known_hosts`). The session runs as unprivileged `yi` (no `wheel`; `security.sudo.enable = false` gang-wide), so Cockpit shows Limited access: no administrative actions, and logs are readable through the `systemd-journal` group.
- **Plugins**: `cockpit-podman` (Podman containers, replaces the former Portainer CE deployment; PAM login), `cockpit-files` (web file manager for browsing, editing, uploading, and downloading files), `cockpit-dockermanager`, `cockpit-machines` (libvirt UI), `cockpit-zfs` (ZFS UI). The last two only add the pages; libvirt and ZFS are not enabled on this host.

### 2.7 WebDAV Server (`modules/services/files/webdav.nix`)

- **Web UI & DAV**: `services.dufs` on `127.0.0.1:24084` behind the local ingress (`https://webdav.aset.love`), streaming with `client_max_body_size 0`, `proxy_buffering off`, `proxy_request_buffering off`, and 1-day timeouts.
- **Storage & Permissions**: Serves `/srv/shares` (`share` and `the.files`) as `yi:yi` (`UMask = "0002"`, `allow-symlink` off so symlinks cannot escape `/srv/shares`, `InaccessiblePaths` hiding `~/.ssh` and `~/.config/sops`).
- **Auth**: Exempt from Authelia's browser redirect (`proxy.authExempt`) so native DAV clients (`davfs2`, Dolphin, `rclone`, Windows, mobile) work; `dufs-auth.service` reads SOPS `samba/credentials/yi` via `LoadCredential`, hashes the password with SHA-512 crypt (`openssl passwd -6`), and renders `/run/dufs-auth/env` (`DUFS_AUTH`) for `dufs.service`, behind `yirukou`'s LAN/tailnet allowlist and PQ mTLS ingress. Health endpoint `/__dufs__/health` drives Homepage's `siteMonitor`.

### 2.8 Gang Documentation (`docs/service.nix`)

- **Web UI**: Bound to loopback behind the local ingress and proxied to `https://docs.aset.love`.
- **Real-Time Auto-Builder**: Watchexec monitors `/home/yi/the.files/nixos/docs` on `yifuwuqi` (debounced by 1500ms).
- **Out-of-Tree RAM Staging**: Copies the bind-mounted `docs/` tree into a `mktemp` directory and dynamically appends the `# Architecture Plans & RFCs` navigation from `src/plans/*.md` there, without modifying the git repository.
- **Serving Daemon**: `darkhttpd` serves `/var/lib/gang-docs/book` as the dedicated `docs` system user with strong systemd sandboxing (`ProtectHome = true`, `SystemCallFilter = [...]`).

### 2.9 Authelia (`modules/services/identity/authelia.nix`)

- **Role**: The one login for every gated vhost. `yirukou` asks its AuthRequest endpoint before proxying ([the gate](dns-and-proxy.md#221-authelia-gate-forward-auth)); the portal itself is `https://authelia.aset.love`, outside the gate.
- **Identity**: A declarative file backend rendered from a sops template (`services/authelia/users/yi` holds the argon2id digest), so password reset and change are disabled and passwords change in sops. Every gated host requires password + TOTP (`access_control.default_policy = two_factor`).
- **TOTP enrolment**: The filesystem notifier writes the one-time confirmation code to `/var/lib/authelia/notification.txt` (read it as root).
- **Storage**: PostgreSQL over the unix socket with peer auth: the unsuffixed instance runs as `authelia`, the role `pgDatabases` creates, so no database password exists. `services/authelia/storage-encryption-key` encrypts the TOTP secrets at rest. Sessions persist in host-local Valkey (`db 2` over `/run/redis/redis.sock`, encrypted with `services/authelia/session-secret`).
- **Backups**: `postgresqlBackup-authelia` dumps the database to `/var/backup/postgresql/authelia.sql.gz` on the `backups` maintenance slot; TOTP enrolments are the only state config cannot recreate.

______________________________________________________________________

## 3. Key Source Files

- `docs/service.nix`
- `modules/services/identity/authelia.nix`
- `modules/services/observe/homepage/`
- `modules/services/ai/searxng/`
- `modules/services/valkey.nix`
- `modules/services/ai/firecrawl.nix`
- `modules/services/ai/sillytavern/`
- `packages/sillytavern/`
- `modules/services/observe/cockpit.nix`
- `modules/services/files/webdav.nix`
- `hosts/yifuwuqi/services.nix`
