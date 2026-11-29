# Authelia Gate: One Login for the Web Fleet

## Status: DEPLOYED & ARR RECONCILED (AWAITING 1H GATE & KEY ROTATION) — on 2026-11-29 09:17:05 -03 `yifuwuqi` switched onto [seerr.nix](../../../modules/services/arr/seerr.nix) (`Download Sync` / `Jellyfin Sync` errors = 0, Seerr `10.42.0.2` 401s = 0), and at 11:09:51 -03 switched onto declarative `Bazarr` (`services.bazarr.settings`), `WebUI\HostHeaderValidation=false`, and `arr-reconcile.service` ([reconcile.nix](../../../modules/services/arr/reconcile.nix), exited 0). Authelia 2FA and passkeys are already enrolled. Still open: `D6c` 1-hour runtime gate + `D6d` leaked API-key rotation, `D2`–`D4` confirmation, `yixiaoqing`, payload hygiene, and Phase G (Forgejo OIDC). Vaultwarden was removed on 2026-11-25 and is inactive.

## Objective

One login for the web fleet, enforced *in front of* services: Authelia + nginx
`auth_request` on `yirukou`.

Acceptance tests:

1. `client -> gate -> service`: every served `yirukou` location answers only
   after Authelia verified a session, except named exemptions, each with a
   reason. Enforced by the `auth-gate` contract.
1. No service keeps a login of its own where the app can drop it. Authelia is
   the only human login; where an app cannot drop its login, that is a named
   exception, never an accident.

Test 1 holds at the edge. Test 2 holds for the services that drop logins.

## Scope note: why there is no store half

This plan originally paired the gate with Vaultwarden as a self-hosted human
credential store, and Phase F migrated dead and dual-use keys into it. That
half is gone: a hosted Bitwarden account already covers the human store, so a
second one added a service, a Postgres role, a permanent auth exemption, two
backup artefacts and a restore drill that had never run — for zero content
(no account, no item, no attachment had ever been created).

The load-bearing asymmetry is that Nix can never read the vault: evaluation is
pure and offline, and anything Nix reads lands world-readable in `/nix/store`.
Machine-facing secrets therefore stay in SOPS permanently, whatever their human
readability. With the vault retired, SOPS is the only store, and the rules below
keep it honest.

## Current state (deployed and verified, 2026-11-25)

- **Gate**: `yirukou`'s built `nginx.conf` carries 21 gated server blocks, 22
  `auth_request` lines, 43 `authelia-check` references and 22 `Remote-User`
  sets. Probes from `yifuwuqi`: `grafana` → `302 https://authelia.aset.love/?rd=…`,
  `forgejo` → `302`, `attic` → `200` (exempt), `authelia` → `200`.
- **Login**: 2FA and passkeys are already enrolled for `yi` (Authelia `info` logs
  only emit `requires 2FA` warnings on `/api/firstfactor` without logging
  successful second-factor/WebAuthn completions).
- **CI**: `forgejo-runner` tasks 1115–1118 cloned `http://127.0.0.1:24200`, so
  the checkout is off the gate.
- **Backups**: `postgresqlBackup-authelia` is installed on the `01:30` slot and
  ran at `2026-11-29 01:32:44 -03`.
- **Hosts**: `yitaishi` runs the new generation (substituter
  `attic.aset.love/yi`, SSH alias `forgejo.aset.love`). `yixiaoqing` times out
  on the tailnet and still runs the pre-rename generation.

## Live breakage and stale names (fix list)

**Re-measured 2026-11-29 09:27 on `yifuwuqi` (post-switch).** After switching onto `seerr.nix` at `09:17:05 -03`, Seerr's `Download Sync` and `Jellyfin Sync` errors and Seerr's `10.42.0.2` Authelia 401s dropped to zero. Remaining live failures from `10.42.0.2` and local services:

- **Bazarr still dials the gated hostnames.** At `09:02:26`, `bazarr` hit `https://sonarr.aset.love/api/system/status?apikey=…` (Authelia 401 leaking `sonarr`'s API key + JSON decode error), and at `09:12:47` failed `Radarr` (`Connection Error`). Fix: point Bazarr's Sonarr (`127.0.0.1:24989`) and Radarr (`127.0.0.1:24878`) settings at loopback with SSL off.
- **Prowlarr indexers in the \*arr apps are disabled / unconfigured for loopback.** `radarr`/`sonarr`/`lidarr`/`readarr` all log `FetchAndParseRssService: No available indexers` (`09:11–09:26`) after prior `https://prowlarr.aset.love/<id>/api?t=caps&apikey=…` 401s. Fix: repoint Prowlarr Apps to loopback and sync indexers (`D6e`), re-enabling disabled indexers.
- **qBittorrent clients fail in Radarr/Sonarr.** Hourly `DownloadMonitoringService: Unable to retrieve queue and history items from qBittorrent` warnings persist (`08:38–08:43`); ensure client URLs use `127.0.0.1:24080` per [arr-stack.md](../services/arr-stack.md#port-remap--declarative-wiring).
- **Leaked API keys**: Radarr, Sonarr, and Prowlarr keys appeared in Authelia/Radarr query-string logs (journald and Loki 168h) up to `09:17:00` — rotate them in `D6d`.
- **Legacy names still in clients**: the authz log shows `cache.aset.love`
  (205 narinfo fetches), `agent.aset.love` (89), `home.aset.love`,
  `homepage.aset.love/*`. None is in the tree (`rg` finds no
  `cache.aset.love`), so the consumers are unmanaged clients or the undeployed
  `yixiaoqing`/`yichuang`. A substituter still pointing at `cache.aset.love`
  cannot fetch.

## Decisions still in force

- **SOPS is the only secret store.** Machine-facing keys live there and nowhere
  else, enforced by the fact that Nix cannot read anything else at eval time. A
  human who needs to know a value records it in the hosted Bitwarden account as
  a pointer to the SOPS path; the SOPS value stays authoritative.
- **Named exemptions, each with a reason in code.** `attic` (Attic tokens,
  cannot follow a redirect), `jellyfin` and `pinepods` (TV/mobile/podcast
  clients cannot complete a browser login), `authelia` (the portal), plus
  `dns.aset.love/dns-query` as a machine protocol. The `auth-gate` contract
  restates the same list as policy.
- **Per-service disposition, remaining rows**: Forgejo keeps its own login
  behind the gate — header auth is rejected because any local account on
  `yifuwuqi` could send `Remote-User: yi` to loopback and have CI run that code
  as `nix-builder` (Phase G replaces it with OIDC). Seerr keeps its own login
  (no OIDC, no header login). Cockpit keeps PAM (the OS password is
  `passwords/yi`). AdGuard Home keeps its first-run admin account. Attic keeps
  tokens.
- **Dropped logins stay dropped**: Grafana (`auth.proxy` on `Remote-User`, org
  `Admin`), the five \*arr apps and Bazarr (`External` / `auth.type = null`),
  slskd (`web.authentication.disabled`).
- **HTTPS git remotes do not work from non-browser clients.** `origin` is
  `ssh://forgejo@forgejo.aset.love:24212/…`; CI and auto-maintenance use
  loopback `127.0.0.1:24200`.

## Phases

### Phase C — Deploy (User)

- [x] (User) C1 `yirukou`, then `yifuwuqi`. Done 2026-11-25 13:47.
- [ ] (User) C2 `yitaishi` is done; `yixiaoqing` still runs the pre-rename
  generation and times out on the tailnet (`100.69.0.3:24212`). Deploy it when
  reachable.

### Phase D — Runtime verification

- [x] (AI) D1 Services active on both hosts, no startup errors. Evidence in
  Current state.

- [ ] (User) D2 Gate proof from a LAN browser (my probes ran on `yifuwuqi`,
  which is inside the mesh):

  ```bash
  curl -sI https://grafana.aset.love/ | sed -n '1p;/^location/Ip'      # 302 -> authelia, rd encoded
  curl -sI https://attic.aset.love/yi/nix-cache-info | head -1          # 200 (exempt)
  ```

- [ ] (User) D3 Browser check via `https://authelia.aset.love` (2FA and passkeys
  are already enrolled): Grafana shows `yi` as Admin; the \*arr UIs, Bazarr and
  slskd open with no prompt; OpenCode opens with no password prompt; Forgejo
  and Seerr show their own login.

- [ ] (User) D4 Fail closed: `systemctl stop authelia` on `yifuwuqi` →
  `curl -sI https://grafana.aset.love/` is `500` while Attic stays `200`; then
  `systemctl start authelia`.

- [x] (AI) D5 CI clones over loopback (`forgejo-runner` task log).
  Auto-maintenance's own fetch/push still needs one scheduled run to appear in
  the log. 2026-11-29: all 48 checkouts in seven days of
  `forgejo-runner-yifuwuqi` used `http://127.0.0.1:24200`, but no line names
  the auto-maintenance job, so its push is still unconfirmed.

- [x] (AI) D6a Repoint Seerr's mutable app URLs declaratively, in
  [seerr.nix](../../../modules/services/arr/seerr.nix): `seerr.preStart` overlays
  `settings.json` (every Radarr/Sonarr server and a configured Jellyfin go to
  `127.0.0.1`, API keys from sops via `LoadCredential`), and
  `sops.secrets."arr/*_api_key".restartUnits` restarts each Arr unit plus
  `seerr.service` on key rotation. The pure jq transform is example/smoke-tested
  by `checks.x86_64-linux.seerr-settings-overlay` (guards, fail-closed
  credential checks, mode `0600`, absent-`jellyfin` boundary, and idempotence).

- [x] (User) D6b Switch `yifuwuqi` (done `2026-11-29 09:17:05 -03`: `seerr`
  `preStart` succeeded, `Download Sync`/`Jellyfin Sync` errors = `0`, Seerr
  `10.42.0.2` 401s = `0`).

- [x] (AI) D6e-prep Make remaining \*arr stack declarative:

  - Bazarr (`services.bazarr.settings` in
    [default.nix](../../../modules/services/arr/default.nix)): pins
    `127.0.0.1:24989` (Sonarr), `127.0.0.1:24878` (Radarr), SSL off, and
    injects `arr/{sonarr,radarr}_api_key` via `LoadCredential` (`restartUnits`
    restarts `bazarr.service` on key rotation).
  - `arr-reconcile.service` ([reconcile.nix](../../../modules/services/arr/reconcile.nix)):
    reconciles Prowlarr (`FlareSolverr` proxy, `Torrent-Indexer BR` custom
    Cardigann YAML installed via `prowlarr.preStart`, `Applications`,
    `ApplicationIndexerSync`), Radarr/Sonarr/Lidarr/Readarr `RootFolders`,
    `qBittorrent` (`127.0.0.1:24080` with `WebUI\HostHeaderValidation=false` in
    [qbittorrent-vpn.nix](../../../modules/services/qbittorrent-vpn.nix)),
    normalized/re-enabled Prowlarr indexers, and Lidarr's manual `LimeTorrents (Prowlarr)` Torznab entry via local REST APIs, tested by `checks.x86_64-linux.arr-reconcile` and `checks.x86_64-linux.arr-reconcile-vm`.

- [x] (User) D6e Switch `yifuwuqi` so `bazarr.service` and `arr-reconcile.service`
  apply the declarative wiring. Done 2026-11-29 11:09:51 -03 (`arr-reconcile.service` active/exited `0`, `app_updates=17`, `prowlarr_changed=False`; `qBittorrent` `127.0.0.1:24080` answers `200`; `bazarr` and `seerr` active with 0 errors; 0 `10.42.0.2` rejections in Authelia since switch).

- [ ] (AI) D6c Gate (after D6e): zero anonymous Authelia rejections from
  `10.42.0.2` over one hour (including Bazarr's hourly job), zero `No available indexers` / `qBittorrent` / `Bazarr` connection errors, and Radarr's Prowlarr
  indexers fetching `127.0.0.1:24696`.

- [ ] (User) D6d Rotate `arr/{radarr,sonarr,prowlarr}_api_key` in sops and
  switch again: `restartUnits` restarts Radarr, Sonarr, Prowlarr, Seerr,
  Bazarr, and `arr-reconcile` automatically (updating Seerr, Bazarr, Prowlarr
  Apps, synced indexers, and Lidarr's manual Torznab with zero manual UI edits),
  then re-run D6c.

### Phase E — Manual renames (User)

- [x] (User) E1 `origin` is `ssh://forgejo@forgejo.aset.love:24212/yi/nixos.git`
  on this checkout.
- [ ] (User) E2 Find and update whatever still resolves `cache.aset.love`,
  `agent.aset.love`, `home.aset.love`: bookmarks, Bitwarden item URIs,
  substituter configs. `cache.aset.love` matters most — narinfo fetches are
  failing. 2026-11-29: `yifuwuqi`'s substituters list only `attic.aset.love/yi`,
  and the legacy names are not vhosts, so they never reach Authelia; the
  remaining evidence is `yirukou`'s `/var/log/nginx`, which `ai-ssh` cannot
  read.

### Phase F — Payload hygiene (User)

Dead keys, so nothing to migrate — only `sops unset` and a resync. Each has no
consumer in the tree; keep it that way, because removing a declared key while a
module still declares `sops.secrets."<path>"` makes `sops-install-secrets` fail
at activation.

- [ ] (User) F1 `passwords/workd` ([workd.nix](../../../users/home/workd.nix)
  installs `nodejs_26`, no server) and `passwords/nextcloud` (the module is
  commented out of `hosts/yifuwuqi/services.nix`):
  `sops unset secrets/secrets.yaml '["passwords"]["workd"]'` likewise
  `nextcloud`, then `nix run .#secrets`.
- [ ] (User) F2 `services/slskd/web_password` is dead since C1 — slskd renders
  `authentication.disabled: true` and never references the placeholder;
  `tokens/vaultwarden-admin` is dead once `yifuwuqi` switches off Vaultwarden:
  `sops unset secrets/secrets.yaml '["services"]["slskd"]["web_password"]'` and
  (after switching `yifuwuqi`)
  `sops unset secrets/secrets.yaml '["tokens"]["vaultwarden-admin"]'`, then
  `nix run .#secrets`.
- [ ] (User) F3 Confirm the orphans that predate this plan are intended to stay:
  `passwords/filebrowser`, `webdav/htpasswd`, `zerotier/network_id`,
  `services/htpasswd`, `tokens/{gemini,wg-easy,cloudflare-ddclient,cloudflare-acme}`.
  `rg` finds no consumer for any of them. Either `sops unset` each or extend the schema note in
  [secrets.md](../services/secrets.md) with why it is retained.
- [ ] (User) F4 Record in the hosted Bitwarden account the logins that remain
  (Decisions): Forgejo, Seerr, Jellyfin, Pinepods, AdGuard, and the OS password
  behind Cockpit. A reset comes first where the password is unknown
  (CLI/sqlite). The OS login and the Authelia login are stored as crypt and
  argon2id digests in sops, so neither can be recovered — only reset.

### Phase G — Follow-ups (AI)

- [ ] (AI) G1 Authelia OIDC for Forgejo, then disable Forgejo's internal
  sign-in. That removes Forgejo's password without header trust. The client's
  HMAC secret, JWKS key and hashed client secret are new sops paths the user
  creates; the Forgejo auth source is created idempotently in `preStart`.
  Pinepods OIDC is out of scope (Rollout order).

## Rollout order

1. D6e, D6c, D6d first (D6b is switched; `bazarr` + `arr-reconcile` and
   leaked-key rotation remain).
1. D3 (confirm downstream UIs behind enrolled 2FA/passkeys), D2, D4.
1. D5 and E2 evidence, F, then the C2 remainder.
1. G after one deploy cycle. Pinepods OIDC is a non-goal: it stays an exempt
   backend with its own login.
1. Retire: move the open questions that still hold into a "Known limitations"
   section of [dns-and-proxy.md](../services/dns-and-proxy.md), then delete this
   file and its `SUMMARY.md` entry.

## Open questions

- **Session cookie reaches exempt backends.** `authelia_session` is scoped to
  `aset.love`, so Jellyfin, Pinepods and Attic receive it. A compromised exempt
  backend could replay it against gated services, including OpenCode, which the
  ingress authenticates. Stripping it at the edge needs a `map` over
  `$http_cookie` and a runtime test.
- **Loopback is trusted on `yifuwuqi`.** Any local process can drive the
  backends without a login (\*arr, Bazarr, slskd, qBittorrent, SillyTavern,
  Homepage, SearXNG) and can claim any Grafana user. Containers reach SearXNG
  (read-only, gated at the edge) and, through gluetun's shared namespace only,
  an unauthenticated Lidarr.
- **SearXNG stays reachable from every container subnet.** Firecrawl has no
  fixed address, so narrowing that rule needs the gluetun-style fixed network.
  Accepted: the endpoint is read-only and the browser path is gated.
- **Tailnet listeners bypass the gate.** `yitaishi`'s `sd-cpp` (`11437`) and
  `llama-cpp` (`11436`) answer every tailnet peer.
- **Each gated request costs a second mTLS connection** (the subrequest); there
  is no upstream keepalive on `yirukou` yet.
- **Enrolling new TOTP devices needs root** to read the notifier file. SMTP
  would remove that step (existing 2FA/passkeys are already enrolled for `yi`).
- **Session lifetime.** Authelia's defaults (1h expiration, 5m inactivity)
  are why idle SillyTavern and OpenCode tabs start receiving `401`s. Tune
  `session.inactivity`/`expiration`/`remember_me`, or accept it.
- **Pinepods/Firecrawl hardcoded `postgres`/`pinepods` passwords**
  ([pinepods.nix](../../../modules/services/pinepods.nix),
  [firecrawl.nix](../../../modules/services/firecrawl.nix)) are store-visible
  placeholders on internal-only networks; a separate pass.
