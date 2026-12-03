# Caddy Migration — Research Handoff

Status: **research complete** for both hosts, mechanism by mechanism. The migration stays **Deferred**: no cutover, no proxy/config change; both nginx instances remain the rollback target. Evidence is primary docs plus the exact nixpkgs binary (Caddy **2.11.9**) via `caddy adapt` and loopback runtime probes (HTTP + mTLS). The draft modules in `/tmp/opencode/caddy/*.nix` were reviewed end-to-end; they are **not runnable** (see each host's "draft bugs") and should be rewritten from the corrected mappings here, not patched.

## The two hosts

| Host         | Role         | Owns                                                                                                                                                                                                 |
| ------------ | ------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **yirukou**  | browser edge | 80/443/3443, NixOS ACME cert (referenced, not Caddy-issued), DoH (443) + DDR DoH (3443, h2, exact `/dns-query`), Authelia forward-auth gate, mTLS *client* → yifuwuqi:24120, GoAccess, catch-all 404 |
| **yifuwuqi** | app ingress  | mTLS *server* on LAN:24120, routes by HTTP `Host` to local backends, peer-subject pin (`CN=yirukou-client`), machine paths (exporters, loki)                                                         |

`yitaishi` is a backend (sd-cpp over Tailscale), not a migration target.

## Evidence method

- Binary: `/nix/store/if5p5vj18bgy2bmg0f957cxp85a35ill-caddy-2.11.9/bin/caddy` (nixpkgs master; `nobadger`/`nomysql`/`nopgx`; embedded CA bundle stripped → system store).
- Adapters: `/tmp/opencode/caddy/adapt-fixed.Caddyfile` (corrected full edge shape, adapts clean) and `adapt-order.Caddyfile` (draft-faithful ingress shape), summarised with `summary.mjs` → `*.json`.
- Runtime: `runtime.Caddyfile`, `tlsprobe.Caddyfile`, `spoofprobe.Caddyfile` + `*.out` (loopback ports, self-signed certs; no system change).
- Docs: caddyserver.com/docs (reverse_proxy, forward_auth, respond, tls, global options, concepts, log), nixpkgs Caddy module source, Authelia Caddy integration, goaccess.io/man.

## Cross-cutting findings

### Directive order is fixed by directive type, not source order

Verified from adapted JSON on 2.11.9: `forward_auth` < `handle`/`handle_path` < `respond` < `reverse_proxy` < `file_server`; `request_body` sits before `reverse_proxy`. Consequences:

- A bare `respond @x 403` written after a `handle` still runs after it; any `handle` route that matches bypasses the check. Runtime proof: the draft ingress shape answered `Host: attic.test` with the catch-all 404 before `reverse_proxy @attic`; the DoH `handle /dns-query*` bypassed `lan_only`; the DDR `respond @ddr 403` was dead.
- Use `route { … }` wherever nginx order matters (access → auth → content). Inside `route`, order is literal and `handle` works inside it (verified). This is now the pattern in the plan's Phase 1 example.
- Docs: directives "sorted according to a specific default directive order unless in a `route` block".

### `respond` takes status-or-body first, then status

`respond [<matcher>] <status>|<body> [<status>]`: the first non-matcher argument is a 3-digit status, otherwise a body, and "if it is a body, the next argument can be the status code". Therefore `respond 200 "text"` compiles to `body: "200"`, `status_code: "text"` → **runtime 500** (probe). Correct forms: `respond "text" 200`, `respond "unknown host\n" 404`; a lone numeric arg is a status (`respond 403`). Draft hits: apex, catch-all, `yirukou.local`.

### Site addresses, bind, catch-all

- A host in a site address is a **Host matcher** (and SNI for certificate selection), not a bind. An **IP** in the address is a host matcher too: `https://10.0.0.6:24120` produced `listen :24120` (all interfaces) + `route match host 10.0.0.6`, and its TLS policy required client certs only for SNI = the IP; the default policy had no `client_auth` → mTLS silently skipped for real clients, and app Hosts never matched. Correct shape: `:24120 { bind <ip> … }` (port-only site).
- A bare `{ … }` site block is parsed as **global options** unless it is first → adapt error. Catch-all = `:443 { tls <cert> <key>; respond "unknown host\n" 404 }`, plus `http://:80 { redir https://{host}{uri} permanent }` for nginx's `forceSSL` behaviour.
- Unmatched requests in a server that has a site return **200 empty** (runtime), not 404 → add a catch-all `respond` wherever nginx returned 404.

### TLS: explicit certs; ACME stays with NixOS

- `tls { cert …; key … }` is a **hard error** ("unknown subdirective: cert"); certs are positional: `tls <cert> <key> { client_auth … }`.
- A `:443` site without `tls` triggers automatic HTTPS (Caddy issues its own certs — violates keep-NixOS-ACME). Every `:443` site, including the catch-all, must reference the NixOS ACME cert. Caddy 2.11 compiles site certs into a separate `apps.tls` app (`certificates.load_files`), not `apps.http.tls`.
- `useACMEHost` (nixpkgs) confirmed: emits `tls <dir>/cert.pem <dir>/key.pem` per site; sets `security.acme.certs.<name>.group = "caddy"` and asserts access for `caddy.service` only. Caveat: other consumers of the `aset.love` cert (AdGuard DoT :853, any remaining nginx) need group access separately. Renewal hot-reloads Caddy.
- Firewall: the module's `openFirewall` opens only 80/443; 3443 and 24120 stay manual.
- `strict_sni_host` is **automatically ON when client authentication is configured** (docs); Host ≠ SNI → **421 Misdirected Request** (probe). This is the ingress tension: keep it on and route on the SNI names (per-app SNI/SAN) or use the authenticated-path option with Host = SNI = `yifuwuqi.lan`.

### Upstream Host and forwarded headers

- Caddy passes incoming headers unchanged except `X-Forwarded-For`/`-Proto`/`-Host`, which it sets; "for these … headers, by default, the proxy will ignore their values from incoming requests, to prevent spoofing."
- Auto `Host: {upstream_hostport}` since 2.11 applies to **HTTPS upstreams**; verified that a plain-HTTP upstream after TLS termination receives the **client** Host (`localhost:18097`), not the upstream hostport. Hence:
  - edge→ingress hop (HTTPS): add `header_up Host {hostport}` to preserve the app domain — required (the ingress routes on it).
  - ingress→backend (HTTP): Host already passes through as the app domain; the draft's `header_up Host <domain>` is redundant but harmless.
- XFF: default = replace with the direct peer; `servers { trusted_proxies static <cidr> }` = **append** (`1.2.3.4, 127.0.0.1`, runtime) = nginx `$proxy_add_x_forwarded_for`. 2.11 requires the `static`/`file` IP-source module — bare CIDRs fail ("module not found"). Without it, backends lose the browser IP behind the ingress.
- `X-Real-IP`: Caddy never sets it and passes it through unchanged. nginx's `recommendedProxySettings` sets it on the edge → add `header_up X-Real-IP {remote_host}` on the edge so backends still see the browser.
- Caddy adds a `Via` header (nginx does not) — note for backends and log processing.
- WebSockets: `reverse_proxy` upgrades natively; nginx's `websockets = false` services cannot be made non-upgrading (Caddy is more permissive).

### Metrics, encode, logs, Server

- `admin off` disables the admin API, which is where the global `metrics { per_host }` option is served (default `localhost:2019`). Choose: keep admin on loopback and scrape, or accept no Caddy metrics. (Open.)
- 2.11.9 ships gzip + zstd encoders (no brotli). nginx `recommendedGzipSettings` → `encode zstd gzip`; the draft omits `encode` entirely.
- Access logs are opt-in per site via `log` ("Enables and configures HTTP request logging (also known as access logs)"). GoAccess supports Caddy JSON natively: `--log-format=CADDY` ("CADDY | Caddy JSON structured access logs"; default subformat 'local/info' — fixture test needed).
- `Server: Caddy` (no version) is sent by default ≈ nginx `server_tokens off`; `header -Server` removes it exactly.

## yirukou (edge) — verified mapping

### ACME / certs — CONFIRMED, one caveat

- `useACMEHost` emits a static `tls` per site; Caddy serves the NixOS chain and does not issue its own. Caveat: the ownership assertion covers `caddy.service` only; AdGuard's DoT `:853` consumer and any remaining nginx need access via the cert's group (or a shared group).
- The `acme-<domain>` bootstrap unit, `extraLegoFlags` (Cloudflare resolvers) and daily renewal timer stay as they are; renewal triggers `caddy reload`.

### Machine listener `:24120`

- nginx `mkMachineVhost`: listens on **this host's** LAN IP (`addr = host.network.lan.ipv4.host`), `allow ${centralLan}; deny all;`, chain-only client verification (`machineVerify` = `chainOnly`, no subject pin), exporter paths `/<name>/` → `proxy_pass http://127.0.0.1:<port>/` (trailing slash → prefix stripped), everything else 404.

- Caddy:

  ```
  :24120 {
      bind <own-lan-ip>
      tls <serverCert> <serverKey> {
          client_auth { mode require_and_verify; trust_pool file <ca> }
      }
      handle_path /<name>/* {
          @bad not remote_ip <centralLan>
          respond @bad 403
          reverse_proxy 127.0.0.1:<port>
      }
      handle { respond "not found\n" 404 }
  }
  ```

  `centralLan` is the **allowlist** (the central host), not the bind. `handle_path` matches `/name/` and below (not `/name`), same as nginx; `handle /<name>/` is exact-only and 404s `/<name>/metrics` (runtime). Upstream paths are a hard error.

- Optional fidelity: `servers <own-lan-ip>:24120 { protocols h1 }` if the machine listener must stay h1-only (nginx has no `http2` there); otherwise the generic `servers { protocols h1 h2 }` reaches it.

### DoH on 443

- nginx: prefix `location /dns-query` + `proxy_pass http://127.0.0.1:<port>/dns-query` → upstream path unchanged.
- Caddy: `handle /dns-query* { reverse_proxy 127.0.0.1:<port> }`. `*` is a prefix match and also matches `/dns-queryfoo`, identical to nginx's prefix location (runtime). Upstreams cannot contain paths (adapt: "URLs for proxy upstreams only support scheme, host, and port"); the incoming URI is preserved by default, so omit it.
- Other paths: nginx 404s; Caddy returns 200 empty without a catch-all — add one if fidelity matters.

### DDR on 3443

- nginx: listen LAN IP:3443 only, http2, exact `= /dns-query`, `restrictTo ddrDohTrustedCidrs` on the location, `/` → 404.

- Caddy:

  ```
  https://<dns-domain>:3443 {
      bind <lan-ip>
      tls <cert> <key>
      route {
          @ddr not remote_ip <ddr-cidrs>
          respond @ddr 403
          @dns path /dns-query
          reverse_proxy @dns 127.0.0.1:<port>
          respond "not found\n" 404
      }
  }
  ```

- h2-only: site-level `servers` is a **hard error**; use a global `servers <lan-ip>:3443 { protocols h2 }` **before** the generic `servers { protocols h1 h2 }`. The listener address must include the bind address (docs); verified: srv protocols = `["h2"]`.

- The CIDR gate must precede the proxy (route or inside the handle): as a bare `respond` after a `handle` it is dead.

### Catch-all, apex, yirukou.local

- nginx `_`: `default`, `useACMEHost`, `forceSSL`, `default_type text/plain; return 404 "unknown host\n"` — **no IP restriction**.
- Caddy: `:443 { tls <cert> <key>; respond "unknown host\n" 404 }`; `http://:80 { redir https://{host}{uri} permanent }`. The draft's `import lan_only` on the catch-all diverges (403 from WAN vs nginx 404).
- Apex is **public** in nginx; the draft's `import lan_only` there is a divergence. `header Content-Type text/markdown` + `respond "aset.love is ok" 200` works (header runs before respond).
- `yirukou.local`: `http://yirukou.local { respond "yirukou.local ok" 200 }` (fix the argument order).

### Gate (`forward_auth`) — CONFIRMED semantics

- `forward_auth` is a `reverse_proxy` wrapper: GET, `uri` rewrite, automatically adds `X-Forwarded-Method`/`X-Forwarded-Uri` (plus the XFF/Proto/Host set by `reverse_proxy`); on **2xx** it copies `copy_headers` and continues; otherwise the upstream response is copied to the client (Authelia's own 302 — no `error_page` rewrite).
- `header_up -Authorization` must be **inside** the `forward_auth` block (site-level `header_up` is a hard error). It then strips only the auth hop, exactly like nginx; the main hop keeps the client's Authorization.
- Remote-User spoofing: forward_auth compiles to **delete** `Remote-User` on success, then set it only when the auth response carries it (JSON + runtime). A client-supplied `Remote-User` never reaches the backend, even when the 2xx omits it — nginx's `proxy_set_header Remote-User $authelia_user` behaviour is matched.
- Ordering: with the default order, `forward_auth` runs before a bare `respond`/`handle`; put the LAN check first with `route` (nginx: access before auth). For sites without handles a late `respond` still blocks, but a `handle`-intercepted path bypasses it.

### GoAccess

- nginx: gate + `root /var/lib/goaccess; index index.html`; `/ws` proxyWebsockets (the 3600 read/send timeouts are dead — the recommended include's 60 s wins).

- Caddy:

  ```
  route {
      import lan_only
      import gate
      @ws path /ws
      reverse_proxy @ws 127.0.0.1:7890 {
          transport http { read_timeout 1h; write_timeout 1h }
      }
      root * /var/lib/goaccess
      file_server
  }
  ```

- Timeout: nginx effective 60 s vs draft 1 h — decide (Open).

- Logs: add `log` (JSON default) to the edge sites and run GoAccess with `--log-format=CADDY`; fixture test pending.

### sd-cpp

```
route {
    import lan_only
    import gate
    request_body { max_size 128M }
    reverse_proxy <tailscale-ip>:11437 {
        transport http { read_timeout 1d; write_timeout 1d }
    }
}
```

`client_max_body_size` → `request_body max_size` (parses 128M/512M/1G/10M; adapt-clean). nginx's `proxy_read/send_timeout 1d` is dead (60 s effective) — decide whether to preserve 60 s or restore intent.

### OpenCode credential injection — CORRECTED (reload semantics)

nginx renders `Authorization: Basic …` from `passwords/opencode` into `/run/opencode-ingress-credential/*.conf` (oneshot) and includes it by glob. Caddy's native equivalent is `header_up Authorization "Basic {env.OPENCODE_BASIC}"` + `services.caddy.environmentFile = /run/opencode.env`. **Nuance**: systemd reads `EnvironmentFile` at service **start**; `caddy reload` does not re-read it, so password rotation needs a service restart (or an admin-API push), unlike nginx's runtime `/run` file. Verify the rotation path.

### Draft bugs (`/tmp/opencode/caddy/edge.nix`) — all verified

- line 62 `admin off` conflicts with the metrics requirement.
- lines 76–83, 129–132 `tls { cert; key }` → hard error; use positional args.
- line 75 `https://${centralLan}:24120` → wrong (centralLan is the allowlist); it is a Host matcher + SNI-scoped TLS policy, not a bind. Use `:24120` + `bind`.
- line 86 `handle /${name}/` exact + `127.0.0.1:PORT/` upstream → 404 on `/<name>/metrics` and a hard error for the path; use `handle_path /<name>/*` + bare upstream.
- lines 95–98 bare `{ … }` catch-all → global-config error; use `:443` with an explicit cert; `import lan_only` diverges from nginx.
- line 97 `respond 404` (no body) vs nginx `"unknown host\n"`.
- lines 101, 109 `respond 200 "…"` → runtime 500.
- line 107 `import lan_only` on the public apex → divergence.
- lines 133–135 site-level `servers { protocols h2 }` → hard error; move to global `servers <bind>:3443`.
- line 128 DDR has no `bind` (binds all interfaces) and its `respond @ddr 403` runs after the handles.
- lines 152–153, 165–166 `read_timeout`/`write_timeout` under `reverse_proxy` → hard error; nest under `transport http`.
- lines 122–124 DoH upstream carries `/dns-query` → hard error.
- No `tls` on the `:443` sites; no `encode`; no `log`.

## yifuwuqi (ingress) — verified mapping

### Listener

```
:24120 {
    bind <lan-ip>
    tls <serverCert> <serverKey> {
        client_auth { mode require_and_verify; trust_pool file <ca> }
    }
    …
}
```

Not `https://<lan>:24120`: the IP becomes a Host matcher, the listener binds all interfaces, and the TLS policy is SNI-scoped so the default policy does **not** require a client certificate (adapt proof). A port-only site makes `client_auth` global. `strict_sni_host` is auto-on with client auth → Host ≠ SNI = 421.

### Peer pin

- nginx: app vhosts `serverVerify` = chain + `$ssl_client_s_dn = "CN=yirukou-client"` + `allow gateway; deny all`; machine vhost `machineVerify` = chain only + per-location allow of LAN and gateway.
- Caddy: `{tls_client_subject}` = `CN=yirukou-client` (RFC2253; runtime); `{tls_client_subject_dn}` **does not exist** and stays literal → `@wrong_peer` always true → 403 for everything (draft bug).
- Apply the subject+IP pin to **app paths only** (`` @wrong_peer expression `{tls_client_subject} != "CN=yirukou-client" || {remote_host} != "<gateway>"` ``) inside each app handler. Machine paths keep chain-only + `@machine not remote_ip <lan> <gateway>` (the draft's site-level pin would 403 the LAN self-scrape).

### Host routing and ordering

- The draft puts `@name host <domain>` + site-level `reverse_proxy @name` after a no-matcher `handle { respond 404 }`; the handle group runs first → **every app request 404s** (runtime: `Host: attic.test` → CATCHALL). Fix: one `handle @name { … reverse_proxy … }` per app (handle group, ordered), catch-all last; or wrap the site in `route`.
- Or per-app site blocks with app SNI — only if yirukou sends SNI = app domain (`tls_server_name {host}`) and strict_sni_host passes. This is the plan's open SNI-vs-path question.

### Machine paths

- nginx `/<name>/` → `proxy_pass http://127.0.0.1:<port>/` (strip). Caddy `handle_path /<name>/*` (runtime: `/loki/api/v1/push` → `/api/v1/push`); `handle /<name>/` is exact-only and 404s `/<name>/metrics` (runtime). Upstream paths are a hard error.
- Gate inside the handle: `respond @machine 403` before `reverse_proxy` (verified in the adapted JSON).

### App paths

- Plain `http://127.0.0.1:<port>` (or the LAN address for `upstreamLan`); the path is preserved (nginx has no URI part) ✓. `header_up Host <domain>` is redundant (client Host passes through) but harmless.
- `request_body { max_size }` before the proxy; `flush_interval -1` inside `reverse_proxy` for cockpits `noBuffering` (site-level is a hard error); `read_timeout`/`write_timeout` must be inside `transport http`.
- XFF: `servers { trusted_proxies static <gateway> }` to append like nginx's map + `$proxy_add_x_forwarded_for`. Consider the LAN too if self-scrape must trust XFF (nginx machine paths do not set XFF at all).

### Draft bugs (`/tmp/opencode/caddy/local-ingress.nix`, `/tmp/opencode/caddy/proxy-vhosts.nix`) — all verified

- `local-ingress.nix` line 24 `package = pkgs.caddy;` with no `pkgs` arg → Nix eval error.
- line 30 `https://<lan>:<port>` → Host matcher + non-global mTLS (see Listener).
- lines 31–38 `tls { cert; key }` → hard error.
- line 42 `{tls_client_subject_dn}` → nonexistent placeholder; site-level pin also breaks machine paths.
- lines 47–49, 51–55 `handle /<name>/` exact + upstream trailing slash → hard error / 404.
- lines 60–62 catch-all `handle` swallows the app `reverse_proxy` directives.
- `proxy-vhosts.nix` line 121 site-level `header_up` → hard error; line 135 second no-upstream `reverse_proxy { read_timeout }` → hard error; line 136 site-level `flush_interval` → hard error; line 162 `header_up Host {hostport}` is correct; the ingress `reverse_proxy @name` ordering is the swallow bug above.

## Subagent handoff

**Constraint (user-directed): max 1 subagent, split by host.** Main agent = yirukou (edge); the single subagent = yifuwuqi (ingress). The earlier failure mode is recorded so a future session does not repeat it.

### History

- `ses_dc2d1d884ffet9LuZqaBRKzO45` (core HTTP/TLS mechanics): completed; grounded auto-Host, `strict_sni_host`, `tls client_auth`/`trust_pool`, transports.
- `ses_dc2d1d883ffec0cCrP5y6M5UkW` (NixOS/Authelia/log/metrics): errored ("Timed out waiting for response headers").
- `ses_dc28beeeeffejQ7BEyiQRrPmCJ`, `ses_dc2ae808fffec88R5teGUr1nnt` (yifuwuqi retries): errored, same timeout.
- `ses_dc27601eaffeayzGKMsqDVVWKM` ("Caddy research: yifuwuqi ingress (retry)"): stuck ~50 min with no update; cancelled this session via the local server API (`POST /api/session/<id>/interrupt` on `127.0.0.1:24010`, result `{"interrupted":true}`). **No subagent is active now.**
- Root cause of the earlier "both subagents looked like yifuwuqi" bug: they were split by concern, not by host, and both carried the two-host context.

### What the yifuwuqi research delivered, and what survived verification

- Site address = SNI/Host matcher — confirmed; sharpened: an IP in the address is a **Host** matcher, not a bind.
- `useACMEHost` mechanism — confirmed.
- `strict_sni_host` auto-on with client auth — confirmed (421 probe).
- **Corrected:** `{tls_client_subject_dn}` is not a real placeholder; `{tls_client_subject}` is `CN=…`. The "PEM-encoded DER" claim was an artifact of the nonexistent placeholder.
- **Corrected:** `trusted_proxies` is not "proxy-protocol only"; `trusted_proxies static <cidr>` parses and appends XFF (runtime).
- **Corrected:** auto-Host `{upstream_hostport}` is HTTPS-upstream-only; HTTP upstreams pass the client Host (runtime).

### Handoff instruction

The research is complete enough to stop the subagent split; a future session can work directly. If a subagent is used, keep the max-1/by-host rule: yirukou = main agent, yifuwuqi = the one subagent, and give it this document plus the `/tmp` artifacts. Do not relaunch the same prompt without scoping it to one host.

## Open questions (remaining)

- **Ingress routing**: per-app SNI/SAN (Host = SNI passes `strict_sni_host`) vs the authenticated path `/apps/<name>/…` with Host = SNI = `yifuwuqi.lan` (plan open question).
- **Timeouts**: nginx's effective proxy timeout is 60 s on both hosts (the `1d`/`1h` values are dead under the recommended include / nginx default). Caddy defaults to no timeout. Decide whether to preserve 60 s or restore the intent; the draft uses 1 h/24 h/1 d.
- **Metrics**: keep the admin API on loopback and scrape `metrics { per_host }`, or `admin off` and lose Caddy's own metrics.
- **GoAccess pipeline**: confirm `--log-format=CADDY` parses the edge's JSON fields on a fixture; decide which sites need `log`.
- **Server header**: `Server: Caddy` (no version) is already ≈ `server_tokens off`; use `header -Server` only if the header must disappear.
- **WebSockets**: accept Caddy's always-upgrade behaviour for services nginx marked `websockets = false`.
- **LOC**: re-run the maintained-LOC comparison after the `route`/`encode`/`log` additions (the earlier ~−15 % figure predates them).
- **checks.nix**: replacement contracts for the auth-gate host-select invariant, machine/app path separation, and strict SNI/Host.

## Next steps (Caddy research only)

1. (User) Decide the open questions above; then re-run the LOC comparison.
1. (AI) If the prototype is wanted, rewrite the three draft modules from the corrected mappings in this document; keep them out of the repo while the plan is Deferred.
1. (AI) Phase 1 fixtures: synthetic certs, `caddy adapt`/`validate`, the per-behaviour equivalence matrix (redirects, auth failures, client IP, upstream Host/SNI, GoAccess, DoH/DDR), and the `checks.nix` contracts.

## Scratch (in `/tmp` — may be wiped)

- `/tmp/opencode/caddy/{edge,proxy-vhosts,local-ingress}.nix` — draft Caddy NixOS modules (reviewed, not runnable).
- `/tmp/opencode/caddy/adapt-fixed.Caddyfile`, `adapt-order.Caddyfile`, `runtime.Caddyfile`, `tlsprobe.Caddyfile`, `spoofprobe.Caddyfile` + `*.json`/`*.out` — evidence.
- `/tmp/opencode/caddy/summary.mjs`, `echo.mjs`, `authstub.mjs` — probes.
- `/tmp/ai/c_*.txt`, `/tmp/ai/c_placeholders.html`, `/tmp/ai/c_goaccess.html` — doc extracts.
- `/tmp/opencode/count.sh` — the LOC counter.

## Pre-existing working-tree changes (NOT from this research — leave alone)

`git status` shows modifications to: `docs/src/plans/caddy-migration-plan.md`, `modules/addresses.nix`, `modules/addresses/network.nix`, `modules/services/adguardhome.nix`, `modules/services/nginx/edge.nix`. These predate this research session. This session edits only `docs/src/plans/caddy-research-handoff.md` and (minimally) `docs/src/plans/caddy-migration-plan.md`.
