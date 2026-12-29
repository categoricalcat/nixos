# DNS and Reverse Proxy Infrastructure

The homelab runs a dual-host recursive DNS pipeline and an Nginx reverse proxy infrastructure that terminates TLS, enforces zero-trust IP allowlists, and routes traffic to backend daemons.

______________________________________________________________________

## 1. DNS Architecture

One recursive pipeline, on `yirukou`, and one stub that forwards to it.

```text
┌─────────────────────────────────────────────────────────────┐
│                    LAN & Mesh Clients                       │
└──────────┬───────────────────────────────────┬──────────────┘
           │ Query (DHCP: 10.42.0.1,           │ Query (DHCP: 10.42.0.2,
           │ RDNSS fd75:c55f:6d19:1::1)        │ RDNSS fd75:c55f:6d19:1::2)
           │                                   ▼
           │                    ┌─────────────────────────────┐
           │                    │  yifuwuqi systemd-resolved  │
           │                    │  stub :53, Cache = "no"     │
           │                    └──────────────┬──────────────┘
           │                          DoT :853 │ #dns.aset.love
           ▼                                   ▼
┌─────────────────────────────────────────────────────────────┐
│                      yirukou DNS Node                       │
│  ┌───────────────────────┐                                  │
│  │ AdGuard Home (:53)    │                                  │
│  │ 64MB Cache, Hagezi    │                                  │
│  │ Local DNS Rewrites    │                                  │
│  └───────────┬───────────┘                                  │
│              │ [::1]:5335                                    │
│  ┌───────────▼───────────┐                                  │
│  │ Unbound Resolver      │                                  │
│  │ (Recursive DNS)       │                                  │
│  └───────────┬───────────┘                                  │
│              │ unix socket                                   │
│  ┌───────────▼───────────┐                                  │
│  │ Valkey L2 Cache       │                                  │
│  │ (512mb, local only)   │                                  │
│  └───────────────────────┘                                  │
└─────────────────────────────────────────────────────────────┘
```

Only `yirukou` runs AdGuard Home and Unbound (`modules/services/dns/adguardhome.nix`,
`modules/services/dns/unbound.nix`); it is the LAN's recursive and internal
authoritative resolver. Kea DHCP hands out both `10.42.0.1` and `10.42.0.2`,
and RA RDNSS advertises both ULAs (`fd75:c55f:6d19:1::1` and
`fd75:c55f:6d19:1::2`). While `yirukou` is healthy, `yifuwuqi`'s
`systemd-resolved` stub (`Cache = "no"`) forwards every query straight back to
`yirukou`'s AdGuard over verified DoT (`#dns.aset.love:853`), so all LAN
devices remain forcibly governed by `yirukou`'s filtering and authority. If
`yirukou` DNS fails, `yifuwuqi`'s `dns-recovery` timer detects the direct
`:853` DoT probe failure and swaps `resolved` via a runtime drop-in to verified
Quad9 DoT (`9.9.9.9#dns.quad9.net`, `149.112.112.112#dns.quad9.net`,
`DNSOverTLS = "yes"`), restoring `yirukou:853` automatically once the probe
recovers.

Local DNS is dual-stack over the LAN ULA with IPv6 preferred and IPv4 kept as
fallback everywhere: host resolvers list the ULA or `::1` before IPv4, and
AdGuard reaches Unbound over `[::1]:5335` before `127.0.0.1:5335`. Nothing here
depends on public IPv6 — there is no IPv6 default route or egress, so public
domains and all proxy/backend traffic are contacted over IPv4. Background:
[IPv6 ULA vs GUA](../networking/ipv6-ula-gua.md).

The stub is a single encrypted hop, not a second cache. `yifuwuqi` configures
its DoT upstreams globally in `services.resolved.settings.Resolve` with no
per-link `DNS=` on `eno1`, while `enp4s0` runs `UseDNS = false`, `tailscale0`
runs with `acceptDns = false`, and `FallbackDNS` is empty. Neither primary nor
`dns-recovery` failover ever falls back to plaintext DNS; the `resolver-path`
contract pins all of these invariants.

### 1.1 AdGuard Home (The Edge Filter)

- **Binding**: `yirukou` binds explicit addresses; the `::` wildcard is gone.
  Because the RDNSS targets are now static ULAs instead of rotating link-local
  addresses, `yirukou` can list them directly: `::1`, `fd75:c55f:6d19:1::1`,
  `fd75:c55f:6d19:2::1`, `127.0.0.1`, `10.42.0.1`, and its Tailscale address.
  It also binds VLAN 42's `10.42.42.1` for DHCPv4 clients.
  No listener binds a WAN address. Web management is IPv4 on port `3333`.
- **Memory Caching**: 64 MiB in-memory cache (`cache_enabled = true`, `cache_optimistic = true`, `cache_ttl_max = 300`, `cache_optimistic_max_age = "1h"`) with `GOMEMLIMIT = 1024MiB`. `adguardhome.service` uses loose `wants`/`after` ordering on `unbound.service` (not `bindsTo`/`partOf`), so Unbound restarts do not tear down AdGuard or its optimistic cache.
- **Filtering Blocklists**:
  - `Hagezi Multi PRO` (Tracker & malware protection)
  - `Hagezi TIF` (Threat Intelligence Feeds)
  - Custom rules: `||api.miwifi.com^`
- **DNS Rewrites (split-horizon only)**:
  - `*.aset.love` $\\to$ `10.42.0.1` (Points all subdomains to `yirukou` reverse proxy)
  - `ssh.aset.love` $\\to$ `10.42.0.2` (Plain SSH to `yifuwuqi` on `24212` over the LAN and the Tailnet subnet route; the Cloudflare tunnel is `cloudflare.aset.love`)
  - Optional private rewrites from `/persist/keys/adguardhome/rewrites.yaml` (`0640 root:nginx` inside `0750 root:nginx` on `yirukou`): YAML list of `{ domain, answer, enabled? }` entries (e.g. `- domain: local.work.com` / `answer: 10.42.0.2`; `enabled` defaults to `true`) appended in `adguardhome` `preStart` via `yq-go`, keeping private hostnames out of git, `/nix/store`, and SOPS. Restart `adguardhome` after editing.
  - Internal `.lan` and `.ts` host records plus reverse PTRs live authoritatively in Unbound (projected from `allAddresses.hostRecords`); `.local` is no longer served via unicast DNS (RFC 6762).
- **Encrypted DNS Endpoints**:
  - DNS-over-TLS (DoT): Port `853` on `dns.aset.love` (manual clients + `yifuwuqi` stub; ACME `reloadServices` restarts `adguardhome.service` on cert renewal; AGH DDR omits DoT without IP SANs on the ACME cert)
  - DNS-over-QUIC (DoQ): Port `853` on `dns.aset.love`
  - DNS-over-HTTPS (DoH): nginx terminates TLS on `443` for the trusted LAN and accepts both `/dns-query` and `/dns-query/<ClientID>`. The DDR listener on `3443` binds only the IPv4 address returned for `dns.aset.love` and accepts only exact `/dns-query`, for the LAN and VLAN 42. Both listeners forward HTTP to AdGuard on loopback (`trusted_proxies = ["127.0.0.1/32", "::1/128"]`, `serve_http3 = false`). AdGuard's own HTTPS listener is loopback-only; its configured port is what DDR advertises.
- **DDR**: `dns.handle_ddr = true`. AGH answers SVCB for `_dns.resolver.arpa` with target `dns.aset.love` (DoH `:3443`, DoQ `:853`). The `:53` intercept still delivers those queries to AGH. Unbound does not serve this name. There is no DNR (Kea stays DHCPv4-only; RA is RDNSS only).
- **Upstream Forwarding**: Queries forward to local Unbound at `[::1]:5335` and `127.0.0.1:5335` (`fallback_dns = []`, `upstream_timeout = "5s"`, `use_private_ptr_resolvers = true`). Bootstrap and local PTR upstreams use the same loopback pair with `bootstrap_prefer_ipv6 = false`, and `ipv6_disabled` stays false so ULA AAAA answers work.
- **Blocking**: Custom-IP blocking returns RFC 7534 AS112 `192.175.48.1` for A
  and `2620:4f:8000::1` for AAAA. Only yirukou assigns the sinkhole addresses
  on `br0`. Clients hold no IPv6 default route, so the blocked AAAA is
  unreachable and fails immediately without a round trip.

### 1.2 Unbound (The Recursive & Internal Authoritative Resolver)

- **Binding**: Listens on `127.0.0.1:5335` and `[::1]:5335`; ACLs allow only
  IPv4 and IPv6 loopback.
- **Authoritative Internal Zones & RFC 8806 Root Mirror**: Serves `.lan` and `.ts` as `static` `local-zone`s with forward A/AAAA (`local-data`) and bijective reverse PTRs (`local-data-ptr`) projected from `allAddresses.hostRecords`, returning local `NXDOMAIN` for nonexistent internal names without leaking queries off-net. Mirrors the root zone (`auth-zone "."` from `internic.net` with `zonemd-check = true` and `fallback-enabled = true`).
- **Transport**: `do-ip6` stays `yes` because disabling it would also remove
  the `::1` listener AdGuard uses. Iteration to the internet is IPv4 in
  practice, since `yirukou` has no IPv6 default route (`do-not-query-address: ::/0`).
- **Host-local Valkey L2 Cache**: Configured with `module-config: "validator cachedb iterator"` (`msg-cache-size = 128m`, `rrset-cache-size = 256m`, `unbound.service` `wants`/`after` `redis.service`). `yirukou` runs its own Valkey (`512mb` ceiling) over `/run/redis/redis.sock`; the cache survives Unbound restarts and reboots via RDB snapshots. It is never shared across the LAN: `cachedb` is synchronous, and the thread waiting on redis cannot serve other DNS queries.
- **Stale-While-Revalidate (SWR)**: `serve-expired = "yes"`, `serve-expired-ttl = 86400`, `serve-expired-reply-ttl = 30` ensures queries are answered immediately from cache while background tasks revalidate expiring records.
- **Control Socket & Metrics**: Control socket `/run/unbound/unbound.ctl` allows CLI inspection via `unbound-control` and feeds the Prometheus `unbound-exporter` with extended metrics.

______________________________________________________________________

## 2. Nginx Ingress Reverse Proxy (`modules/services/ingress/nginx`)

`yirukou` serves as the central reverse proxy for the entire infrastructure. It terminates TLS and forwards services hosted on `yifuwuqi` to one local ingress listener, which routes on the preserved `Host` header to the loopback backend. One module composes both hosts' profiles: `modules/services/ingress/nginx/default.nix` imports the role files and gates them on `yi.ingress.role` — `"edge"` on `yirukou`, `"local"` on `yifuwuqi` — and only settings identical in both roles (enablement, server tokens, TLS 1.3-only, network-online ordering) live in the shared entry. Registering a proxied application is one `proxy` annotation on its registry record (`modules/addresses/hosts.nix`): the generator in `proxy-vhosts.nix` derives both proxy hops from that single annotation, and a domain without `proxy` exposes no route. Services on other mesh hosts use explicit Tailscale upstreams.

```text
┌─────────────────────────────────────────────────────────────┐
│                    Nginx Ingress (yirukou)                  │
├─────────────────────────────────────────────────────────────┤
│ • Wildcard ACME TLS (*.aset.love via Cloudflare DNS-01)     │
│ • Zero-Trust ACL: LAN (10.42.0.0/24) + VPN CIDRs allowed    │
├──────────────────────────────┬──────────────────────────────┤
│ Virtual Host                 │ Backend Destination          │
├──────────────────────────────┼──────────────────────────────┤
│ adguardhome.aset.love        │ 127.0.0.1:3333 (Local)       │
│ dns.aset.love                │ 127.0.0.1:3333/dns-query     │
│ goaccess.aset.love           │ /var/lib/goaccess + :7890 ws │
├──────────────────────────────┼──────────────────────────────┤
│ docs / grafana / cockpit /   │ 10.42.0.2:24120 (yifuwuqi    │
│ searxng / nix-cache /        │ local ingress, mTLS;         │
│ forgejo / opencode /         │ routes on Host to loopback)  │
│ sillytavern / homepage / ... │                              │
│ sd-cpp.aset.love             │ 100.69.0.4:11437 (yitaishi)  │
└──────────────────────────────┴──────────────────────────────┘
```

Every service hostname is its registry key (`<key>.aset.love`); the [`vhost-naming`](../../../modules/services/ingress/nginx/contract.nix) contract rejects nicknames.

A catch-all vhost (`server_name _;`, `default_server` on 443 and the port-80 redirect listener) answers unmatched `Host` headers with `404 unknown host`. Without it, nginx falls back to the alphabetically-first vhost (`adguardhome.aset.love`) and unknown subdomains render the AdGuard UI.

`yifuwuqi`'s local ingress (`modules/services/ingress/nginx/local-ingress.nix`) is one nginx listener on the LAN address, port `24120` (`services.ingress.port`). It has one vhost per proxied domain pointing at the loopback backend (a few that cannot bind loopback — jellyseerr, homepage — keep the LAN address, `upstreamLan`), and rejects unknown `Host` headers with `404`. Only `yirukou` may reach it (the `yifuwuqi` firewall allows the gateway only `24120`; the vhosts also `allow`/`deny`). It preserves the real client IP, scheme, and host from `yirukou`'s `X-Forwarded-*`/`X-Real-IP` headers.

`sd-cpp.aset.love` bypasses the `yifuwuqi` ingress because its backend runs on `yitaishi`; yirukou proxies directly to the backend's Tailscale-only listener.

### 2.1 Automated ACME Wildcard Certificates

- Managed via `security.acme` using Cloudflare DNS-01 API challenges.
- Certificate `aset.love` covers both apex `aset.love` and wildcard `*.aset.love`.
- Authenticates using `cloudflare_api_token` managed by Sops-nix.

### 2.2 Access Control & Security

- `restrictedProxyConfig` allows only the trusted LAN (IPv4 `10.42.0.0/24` and IPv6 `fd75:c55f:6d19:1::/64`) on `yirukou`'s proxied and file-serving locations. Tailnet clients reach them through `yirukou`'s subnet route, SNAT'd to `10.42.0.1`. On `yifuwuqi`, app vhosts allow only the gateway's LAN IP at server scope. All their locations, including `/theme-fonts/`, inherit that rule; `ingress-allowlist` rejects location overrides. The default machine vhost keeps its own policy.
- WebSocket proxying (`proxy_set_header Upgrade $http_upgrade;`, `proxy_set_header Connection "upgrade";`) enabled per-service on both hops (defaults on; disabled for docs, forgejo, nix-cache, and searxng which do not use WebSockets).

### 2.2.1 Authelia Gate (forward auth)

Inside the LAN allowlist, every browser-facing location on `yirukou` also asks Authelia before it proxies (`mkAuthGate` in `modules/services/ingress/nginx/proxy-vhosts.nix`). The gate is the only login for services without one of their own.

- Each gated location carries `auth_request /authelia-check;`. That internal location sends a body-less subrequest over the same mTLS hop to the `yifuwuqi` ingress with `Host: authelia.aset.love`, `X-Original-URL` and `X-Original-Method`, and Authelia's `/api/authz/auth-request` endpoint judges the session cookie. Client `Authorization` headers are dropped from the subrequest: they belong to the backend's protocol.
- `2xx` proxies the request with `Remote-User` set to the Authelia user. `401` becomes a `302` to the `Location` Authelia returns: the portal, with the original URL encoded in `rd`. `403` stays `403`; unexpected auth responses and upstream failures fail closed with `500`.
- One session cookie covers `aset.love`, so one login (password + TOTP; `access_control.default_policy = two_factor`) opens every gated host.
- Exemptions and their reasons live on the registry records: `services.<name>.proxy.authExempt` holds the reason a browser login redirect cannot work for that service. The two DoH listeners (`:443` `/dns-query` and the DDR listener's exact `/dns-query`) are hand-written edge vhosts outside app registration, so the [`auth-gate`](../../../modules/services/ingress/nginx/contract.nix) contract pins those two cases by hand. The contract rejects stale or gated exemptions, and requires every other served edge location to use the exact internal Authelia upstream and `Host`. Under any other `Host` the ingress would ask the backend itself, whose catch-all might return `200`.
- The `yifuwuqi` ingress is not gated a second time: it admits only the `yirukou-client` certificate, so every browser request already crossed the gate.
- Header logins: Grafana (`auth.proxy`) trusts `Remote-User` from the loopback ingress, and Digarr (`PROXY_AUTH_ENABLED=true`, `PROXY_AUTH_TRUSTED_PROXIES=127.0.0.1/32,::1/128`) trusts `X-Forwarded-User` mapped from `Remote-User` on `yifuwuqi`'s local ingress. Forgejo deliberately does not: its reverse-proxy auth trusts the header from any loopback client, so any local account on `yifuwuqi` could act as `yi`. It keeps its own login behind the gate.
- OpenCode cannot run without a password, so the ingress presents it: `opencode-ingress-credential.service` renders `proxy_set_header Authorization "Basic …"` from `passwords/opencode` into `/run/opencode-ingress-credential/`, which the opencode location includes by glob.

#### Known limitations

- **Session cookie reaches exempt backends.** `authelia_session` is scoped to `aset.love`, so Jellyfin and Pinepods receive it. A compromised exempt backend could replay it against gated services, including OpenCode, which the ingress authenticates. Stripping it at the edge needs a `map` over `$http_cookie` and a runtime test.
- **Loopback is trusted on `yifuwuqi`.** Any local process can drive the backends without a login (\*arr, Bazarr, slskd, Digarr, qBittorrent, SillyTavern, Homepage, SearXNG) and can claim any Grafana user. Application containers reach SearXNG (read-only, gated at the edge); `gluetun` reaches host DNS only (`soularr` runs natively on the host).
- **SearXNG stays reachable from every container subnet.** Firecrawl has no fixed address, so narrowing that rule needs the gluetun-style fixed network. Accepted: the endpoint is read-only and the browser path is gated.
- **Tailnet listeners bypass the gate.** `yitaishi`'s `sd-cpp` (`11437`) and `llama-cpp` (`11436`) answer every tailnet peer.
- **Each gated request costs a second mTLS connection** (the subrequest); there is no upstream keepalive on `yirukou` yet.
- **Enrolling new TOTP devices needs root** to read `/var/lib/authelia/notification.txt` (SMTP is not configured).
- **Session lifetime.** Sessions persist across `yifuwuqi` reboots in Valkey (`db 2`, `modules/services/identity/authelia.nix`), while Authelia's defaults (`1h` expiration, `5m` inactivity unless "Remember me" is checked) remain why idle SillyTavern and OpenCode tabs start receiving `401`s.
- **Pinepods/Firecrawl hardcoded internal placeholders.** `postgres`/`pinepods` passwords in `modules/services/media/pinepods.nix` and `modules/services/ai/firecrawl.nix` are store-visible placeholders on internal-only container networks.

### 2.3 Inter-Host mTLS

Every hop between `yirukou` and `yifuwuqi` is mutual TLS on that one ingress port, using `service-ca` and per-host leaves (`modules/services/ingress/mtls/default.nix`). The material — CA cert plus each host's own server and client pair — lives in `/persist/keys/mtls/` as `0640 root:mtls` in a `0750 root:mtls` directory: not in git, not in the Nix store, not a sops secret. Nix names the paths; nginx, Prometheus and Vector join the `mtls` group to read them.

- `yirukou` proxies each application domain to `https://10.42.0.2:24120` with `proxy_ssl_verify on`, presenting `yirukou-client`.
- The `yifuwuqi` vhosts require a client certificate **and** pin the subject: `if ($ssl_client_s_dn != "CN=yirukou-client") { return 403; }`. Chain validation alone would admit either host's certificate.
- Upstreams name the peer (`proxy_ssl_name <peer>.lan`) rather than the IP: nginx matches with `X509_check_host()`, which never matches an `IP:` SAN.
- The default vhost on each listener carries the machine paths. Prometheus and Vector cannot set `Host`, so they land there: `/<exporter>/` and, on `yifuwuqi`, `/loki/`. Those locations allow only the addresses that may connect and require a client certificate, but pin no subject — their callers are the scrape and log shippers.
- Minting and distribution are in [secrets.md](secrets.md#internal-service-mtls-certificates); there is no per-host enrolment step.

#### The one hop that is not mTLS

`systemd-resolved` has no client-certificate option at all, so the resolver hop cannot be mutual. `yifuwuqi`'s stub reaches `yirukou`'s AdGuard DoT listener on `:853` with `DNSOverTLS = "yes"` and the name `dns.aset.love`: server-authenticated TLS, verified against the `aset.love` ACME wildcard rather than `service-ca`. That is the only inter-host flow that does not terminate at nginx, and it is an exception recorded here rather than an unstated gap. What it does not change: `:53` and `:853` stay open to LAN and VLAN 42 clients, so the certificate is relay authentication, not admission control — AdGuard's `bind_hosts` and the interface firewall are.

#### Egress allowlist, log-only

`modules/services/ingress/mtls/default.nix` also emits an `mtls-peer` nftables table on both hosts. It matches locally generated packets destined to a peer address and, for a new connection outside the allowlist, logs `mtls-peer:` at warn and accepts. It never rejects: admission is already enforced by the peer certificates, the per-location nginx allowlists and the per-interface firewall, and the output hook cannot tell a Tailnet client's forwarded traffic from the host's own. The allowlist is derived from the same registry as the ingress port, so a new flow shows up in `journalctl -k --grep mtls-peer` instead of failing silently. SSH, ICMP and WireGuard are the enumerated exceptions; see [sysctl-firewall.md](../networking/sysctl-firewall.md#inter-host-egress-allowlist).

______________________________________________________________________

## 3. Key Source Files

- `modules/services/dns/adguardhome.nix`
- `modules/services/dns/unbound.nix`
- `modules/services/valkey.nix`
- `modules/services/ingress/nginx/default.nix`
- `modules/services/ingress/nginx/edge.nix`
- `modules/services/ingress/nginx/proxy-vhosts.nix`
- `modules/services/ingress/nginx/local-ingress.nix`
- `modules/services/identity/authelia.nix`
- `modules/services/overlay/cloudflared.nix`
- `modules/addresses.nix`
