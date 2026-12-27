# Arr Stack Setup Guide

This guide covers the manual bootstrap steps required after deploying the Arr stack (Radarr, Sonarr, Lidarr, Readarr, Prowlarr, Bazarr), qBittorrent, and Soulseek (slskd + soularr).

## Pre-Deployment Requirements

Before the first deployment, you must explicitly generate and populate the API keys in your `secrets.yaml` for the stack. You can quickly generate a block of keys for your `secrets.yaml` by running the following command in your terminal:

```bash
for app in radarr sonarr lidarr readarr prowlarr; do echo "    ${app}_api_key: $(openssl rand -hex 16)"; done
```

Place the output under the `arr:` section in your `secrets.yaml` file. The applications receive these keys as `*__AUTH__APIKEY` environment variables; Recyclarr reads them through systemd credentials (`LoadCredential`), not environment variables.

## Port remap & declarative wiring

Machine clients must use local listeners: the `*.aset.love` names sit behind the Authelia gate, which rejects API calls without a session. Almost the entire stack is now reconciled declaratively on start, switch, and SOPS secret rotation (`restartUnits`):

- **Seerr** ([seerr.nix](../../../modules/arr/seerr.nix)): `seerr.preStart` pins every Radarr and Sonarr server, plus a configured Jellyfin server, to `127.0.0.1` on its registry port with `arr/{radarr,sonarr}_api_key` injected via `LoadCredential`.

- **Bazarr** (`services.bazarr.settings` in `modules/arr/services.nix`): `DYNACONF_*` env vars + `LoadCredential` override `config.yaml` on start with `127.0.0.1:24989` (Sonarr), `127.0.0.1:24878` (Radarr), SSL off, and SOPS API keys.

- **Prowlarr & \*arr SQLite DBs** ([reconcile.nix](../../../modules/arr/reconcile.nix), `arr-reconcile.service`): reconciles via local Servarr REST APIs using `LoadCredential`:

  - Prowlarr `FlareSolverr` proxy (`http://127.0.0.1:24191/`) + `flaresolverr` tag, custom Cardigann definitions installed in `/var/lib/prowlarr/Definitions/Custom/` (`torrent-indexer.yml` targeting `http://127.0.0.1:24181/` and `extto.yml` targeting `https://extto.org/`), local Torznab `BitMagnet` (`http://127.0.0.1:24333/torznab`), declarative public indexers (`Torrent-Indexer BR`, `EXT Torrents`, `Knaben`, `SubsPlease`, `TorrentsCSV`, `YTS`, `nekoBT`, `Internet Archive`, `Shana Project`, `Nipponsei`, `showRSS`, `PandaCD`, `1337x`, `Uindex`, `TorrentDownload`, `Torrent Downloads`), explicit pruning of removed/dead definitions (`eztv`, `eztvl`, `ebookbay`, `filemood`), and `Applications` (`127.0.0.1:{24878,24989,24686,24787}`) followed by `ApplicationIndexerSync` (existing UI-managed public indexers such as The Pirate Bay, Nyaa.si, and LimeTorrents remain untouched).
  - Radarr, Sonarr, Lidarr, and Readarr `RootFolders` (`/persist/media/{movies,tv,music,books}`), `qBittorrent` download clients (`127.0.0.1:24080`, SSL off, categories `radarr`/`tv-sonarr`/`music`/`readarr`), Media Management (`copyUsingHardlinks = true`, `deleteEmptyFolders = true`, `autoUnmonitorPreviouslyDownloaded{Movies,Episodes,Tracks,Books} = true`), Lidarr `Standard` Metadata Profile (`Album` + `EP`, `Studio`/`Live`/`Compilation`/`Soundtrack`/`Remix`/`Demo`/`Mixtape/Street`, `Official`), `All-in-One` Quality Profile (`FLAC 24bit`/`ALAC 24bit`/`FLAC`/`ALAC` with `MP3-320`/`V0`/`AAC-320`/`VBR` fallback, cutoff `FLAC`), and track naming (`renameTracks = true`, per-album `{Album Title} ({Release Year})/` folders), Readarr `Standard` Metadata Profile (`allowedLanguages = "eng, por, null"`, `minPopularity = 10`), `eBook` (`EPUB`/`AZW3`/`MOBI`/`PDF`, cutoff `EPUB`) and `Spoken` (`FLAC`/`M4B`/`MP3`, cutoff `M4B`) Quality Profiles, and book naming (`renameBooks = true`, per-book folders), normalized/re-enabled Prowlarr Torznab indexers, and Lidarr's manual `LimeTorrents (Prowlarr)` Torznab entry.

- **Jellyfin** ([jellyfin.nix](../../../modules/services/media/jellyfin.nix)): `preStart` renders `network.xml` (`127.0.0.1:24096`, `AutoDiscovery = false`, `KnownProxies = [127.0.0.1, 10.42.0.1]`) before Kestrel binds and seeds `services.jellyfin.api_key` into `jellyfin.db` via `LoadCredential`; `jellyfin-reconcile.service` converges `system`, `encoding` (Radeon 680M VA-API + 10-bit HEVC + Vulkan `libplacebo` BT.2390 tone-mapping), `branding`, `libraries`, `users` (reusing `samba/credentials/yi` on cold creation without resetting existing passwords), and `plugins` over loopback, deriving UI culture (`pt-BR`), metadata language/country (`pt`/`BR`), video subtitle download languages (`pt-br`, `en`), and default user subtitle preference (`por`) from `modules/locale.nix` (`config.i18n`). Local `/metrics` is scraped by Prometheus on loopback and blocked with `404` on the `jellyfin.aset.love` ingress vhost.

- **Unbound on `yirukou`**: confirm it can reach its own Valkey at `/run/redis/redis.sock` (host-local; it no longer connects to `yifuwuqi`).

## 1. Authentication

- Access each service's web UI via their respective `*.aset.love` domains through Nginx. The Authelia gate on `yirukou` is the only login: Radarr, Sonarr, Lidarr, Readarr and Prowlarr run with `AuthenticationMethod=External` (`*__AUTH__METHOD`), Bazarr with no auth type, and slskd with web authentication disabled.
- API clients (Prowlarr, Recyclarr, soularr, Seerr) keep using the API keys above over loopback, never the gated hostnames.
- Seerr (`jellyseerr.aset.love`) still has its own login, which it cannot delegate; it sits behind the gate as well.

## 2. Root Folders Configuration

For Radarr, Sonarr, Lidarr, and Readarr, configure the root folders to point to the shared media directory:

- Add `/persist/media/movies` for Radarr
- Add `/persist/media/tv` for Sonarr
- Add `/persist/media/music` for Lidarr
- Add `/persist/media/books` for Readarr

## 3. qBittorrent Setup

The unit enforces the save paths and the network interface on every start, so the only manual check left is the forwarded port:

- **Network Interface**: Verify qBittorrent reports the Gluetun interface and the last of the Proton forwarded ports.
- Paths (`/persist/media/downloads/complete`, `.../incomplete`) are written by the preStart, overriding UI edits of those two settings. Changing them means editing `modules/arr/vpn.nix`.

## 4. Download Client Integration

In each Arr app (Radarr, Sonarr, Lidarr, Readarr), add qBittorrent as a download client:

- Host: `127.0.0.1`
- Port: `24080`
- Category: `music` for Lidarr — the arr app creates the category in qBittorrent on save/test, so nothing has to exist beforehand.
- Provide the WebUI credentials (localhost is auth-allowlisted, so they can be empty).

## 5. Prowlarr Configuration

- In Prowlarr, add your desired indexers (see below).
- Add application integrations for Radarr, Sonarr, Lidarr, and Readarr using Prowlarr server `http://127.0.0.1:24696` and each app's local listener (`http://127.0.0.1:24878` Radarr, `http://127.0.0.1:24989` Sonarr, `http://127.0.0.1:24787` Readarr, `http://127.0.0.1:24686` Lidarr) with the API keys from `secrets.yaml`.
- Sync indexers to the configured applications.

**Indexers reconciled declaratively (`arr-reconcile.service`):**

- **Local indexers (no FlareSolverr):**
  - `BitMagnet` (`http://127.0.0.1:24333/torznab`, `modules/arr/bitmagnet.nix`) — self-hosted DHT crawler built from `pkgs.bitmagnet` sharing Gluetun's ProtonVPN namespace (`HTTP_SERVER_OPTIONS=torznab`, `TMDB_ENABLED=false`, `CLASSIFIER_DELETE_XXX=true`, `DHT_CRAWLER_SCALING_FACTOR=2`), backed by an air-gapped (`--network=none`) PostgreSQL 18 sidecar over `/run/bitmagnet-pg` with a daily `bitmagnet-prune.timer` enforcing a 3 GiB disk ceiling
  - `Torrent-Indexer BR` (`torrent-indexer`, `http://127.0.0.1:24181/`) — local container scraping Brazilian public trackers for pt-BR content (uses FlareSolverr internally inside Gluetun's netns)
- **Custom Cardigann (`/var/lib/prowlarr/Definitions/Custom/`, tagged `flaresolverr`):**
  - `EXT Torrents` (`extto`, `https://extto.org/`) — Meilisearch JSON aggregator with IMDb ID search
- **Native C# (built into Prowlarr, tagged `flaresolverr`):** `Knaben` (JSON meta-search across all 4 apps, including cached RuTracker hits without login), `SubsPlease` (seasonal anime JSON API), `TorrentsCSV` (JSON search API; category `8000` only, no RSS)
- **Upstream Cardigann (all remote indexers tagged `flaresolverr`):** `YTS` (movies JSON API + IMDb search), `nekoBT` (anonymous Torznab anime + `tvdbid` / `ptbr` sub tags), `Internet Archive` (archival books/audio/movies JSON API), `Shana Project` (anime fansub aggregator), `Nipponsei` (Japanese/anime OSTs), `showRSS` (TV RSS feed), `PandaCD` (Creative Commons FLAC/MP3/Opus Torznab), `1337x`, `Uindex`, `TorrentDownload`, `Torrent Downloads`
- **Additional UI-managed indexers:** The Pirate Bay, Nyaa.si, and LimeTorrents remain untouched by `arr-reconcile`.
- **Category `8000 (Other)` note:** `TorrentsCSV` emits only category `8000`; it works in Prowlarr search immediately, and only syncs to an `*arr` app if `8000` is added to that app's Sync Categories in Prowlarr.
- **Pruned / excluded indexers:** `arr-reconcile` automatically removes `EZTV` (`eztv`/`eztvl`, removed upstream 2026-12-27 as malware, `Jackett@b1ef9a67`), `EBookBay` (`ebb.la` TLS mismatch), and `FileMood` (hard HTTP 429 Turnstile).

**FlareSolverr:** `arr-reconcile` ensures a `flaresolverr` tag exists in Prowlarr, attaches it to the `FlareSolverr` proxy (`http://127.0.0.1:24191/`, host publish of the gluetun mapping `24191:8191`), and tags every remote public indexer above (Prowlarr only routes a request through FlareSolverr when `CloudFlareDetectionService.IsCloudflareProtected` detects an actual 403/503 Cloudflare challenge; unchallenged responses incur zero proxy overhead, while local loopback indexers `BitMagnet` and `Torrent-Indexer BR` stay untagged). `modules/arr/vpn.nix` patches `pkgs.flaresolverr` with `flaresolverr-turnstile.patch` (`FlareSolverr/FlareSolverr#1841`) to click Cloudflare's delayed Turnstile checkbox via CDP instead of premature Tab presses. `torrent-indexer` shares the gluetun namespace, so it reaches FlareSolverr at `http://127.0.0.1:8191` via `FLARESOLVERR_ADDRESS` (set in `modules/arr/services.nix`).

**Known limitation — LimeTorrents and Lidarr:** Prowlarr refuses to sync LimeTorrents to Lidarr because its sync test (keywordless query with music categories) returns no results. Workaround: in Lidarr, add it manually via **Add Indexer > Torznab**:

- Name: `LimeTorrents (Prowlarr)`
- URL: `http://localhost:24696/<LimeTorrents-id>/` (the id is the one shown in Prowlarr's indexer list; keep `apiPath` `/api`)

Also remove any stale manual Torznab entries in Lidarr pointing at `prowlarr.aset.love/1` (a duplicate of The Pirate Bay).

## 6. Recyclarr (TRaSH Guides Sync)

Recyclarr is declarative (`modules/arr/services.nix`): keys arrive through systemd credentials (`LoadCredential`), `/var/lib/recyclarr` is locked down (`StateDirectoryMode = 0700`, `UMask = 0077`, `config.yml` `0600`), and the unit orders after `radarr`, `sonarr`, and `sops-install-secrets` while installing `settings.yml`, the local pt-BR custom-format JSON, and the Radarr `language = Any` profile override. It syncs on the maintenance slot `*-*-* 04:15:00` (with up to 5m jitter), so the timer fires around 04:17. Trigger it manually with `systemctl start recyclarr.service`.

Scope for **Radarr** and **Sonarr**:

- **Quality definitions**: `movie` (Radarr) and `series` / `anime` (Sonarr v5 per-profile).
- **TRaSH guide-backed quality profiles**: `All-in-One` (adopted in place onto `UHD Bluray + WEB` on Radarr and `WEB-2160p (Combined)` on Sonarr, allowing 720p–2160p WEB + Bluray with no Remux, `BR-DISK`, `Raw-HD`, or `HDTV`, `until_score = 10000`, and `language = Any` on Radarr) plus `[Anime] Remux-1080p`.
- **TRaSH Custom Formats & groups**: default Unwanted, Repack/Proper, Audio, HDR, Streaming Services, and Release Group Tiers (plus `HD Bluray Tier 01-03` on Radarr and `[HDR Formats] DV (w/o HDR fallback)` on both for Jellyfin client compatibility), with `Bad Dual Groups` excluded on both and Sonarr's `[Optional] Language Profiles` (`Language: Not Original`) skipped so pt-BR dubbed/dual-audio releases are not rejected for their language or group, alongside the local pt-BR custom format from §8 (`delete_old_custom_formats = true`).
- **Radarr `language = Any`**: Recyclarr has no language option and copies the guide's `Original`, so `recyclarr.service`'s `preStart` refreshes the guide clone, rewrites `language` in its Radarr quality profiles, and publishes them as a local `trash-guides` provider (`/var/lib/recyclarr/radarr-any-language`) that overrides the official one. Upstream profile changes still arrive on every sync.
- **Releases the guide defaults still reject (score -10000)**: `x265 (no HDR/DV)` blocks 720p/1080p x265 releases without HDR in `All-in-One`, and `Dubs Only` blocks dub-only releases in `[Anime] Remux-1080p`. Both apply to pt-BR releases too; the +50 pt-BR score does not offset them.
- **Media naming & management**: TRaSH Jellyfin naming (`jellyfin-tmdb` on Radarr, `jellyfin-tvdb` + standard/daily/anime episode formats on Sonarr) and `propers_and_repacks = do_not_prefer` so Custom Formats control Repack/Proper upgrades.

**Lidarr and Readarr**: Recyclarr's schema only admits `sonarr` and `radarr`, so Lidarr and Readarr Metadata Profiles, Quality Profiles, and naming are reconciled declaratively by `arr-reconcile.service` (`modules/arr/reconcile.nix`). Servarr allows a quality group only as a whole, so naming one member (e.g. `FLAC`) enables its entire group, and a cutoff inside a group resolves to that group.

## 7. Soulseek (hard-to-find music via Lidarr)

For music that torrent indexers can't provide (J-pop, indie, niche artists), the stack includes `slskd` + `soularr`:

- **slskd**: Soulseek client running in the gluetun VPN namespace. Web UI at `https://slskd.aset.love` (no login of its own; behind the Authelia gate; `web.https.disabled = true`, `remote_file_management = true`). Completed downloads land in `/persist/media/downloads/soulseek` via atomic same-mount rename from `/persist/media/downloads/soulseek/.incomplete`, `/persist/media/music` is shared read-only (`[Music]/music`, filtering `.nfo`/metadata, 6h cache retention), and `retention` bounds `search.db`, `transfers.db`, abandoned `.incomplete` files, and disk logs.
- **soularr**: native systemd service triggered every 5 minutes (`soularr.timer`); scans Lidarr's wanted list over loopback, searches Soulseek via `slskd` (`127.0.0.1`) with `album_prepend_artist = True`, 24h failed-search backoff (`search_retry_wait_hours = 24`), and 168h failed-peer rotation (`ignore_failed_users = True`), and asks Lidarr to import completed downloads.

Setup:

1. Create a free Soulseek account at <https://www.slsknet.org/> (nickname + password).
1. Store the credentials in `secrets.yaml` under `services.slskd.username` / `services.slskd.password`, then redeploy.
1. Add an album/artist in Lidarr (interactive search is optional — soularr picks up the wanted list automatically).
1. Verify with `journalctl -u soularr`.

**Networking notes:** all Soulseek peer traffic (`slskd`) goes through the Proton VPN tunnel (`gluetun`). `slskd` polls Gluetun's loopback-only control server (`127.0.0.1:8000`, read-only `GET /v1/publicip/ip` and `GET /v1/portforward` role, unpublished to the host) via `integrations.vpn.gluetun` so it waits for the tunnel to settle on startup and after the daily 05:00 VPN rotation. Gluetun forwards two Proton ports (`VPN_PORT_FORWARDING_PORTS_COUNT = "2"`): `slskd` listens on the first (`port_forwarding: true` overrides `listen_port: 2234`) and qBittorrent on the last. `slskd` disconnects from Soulseek while no port is assigned. Every \*arr web UI, including Lidarr, binds loopback behind the `yifuwuqi` local ingress, and `soularr` reaches both Lidarr and the host-published `slskd` API over `127.0.0.1`.

**HTTP proxy:** gluetun also runs an unauthenticated HTTP proxy, published loopback-only at `127.0.0.1:8889` (port 8888 inside the namespace). Prowlarr's indexer proxy or an arr app's own proxy settings may point at it; the LAN and tailnet addresses no longer answer, so any stored consumer must use the loopback address.

## 8. Brazilian Dubbed Content (pt-BR)

To automatically discover and download foreign movies and TV shows with Brazilian Portuguese voice acting (Dublado / Dual Áudio):

**1. Prowlarr Indexer Setup:**
The `torrent-indexer` container scrapes Brazilian public trackers (comando_torrents, bludv, filme_torrent, etc.) as a JSON API on `http://127.0.0.1:24181/`, backed by an in-namespace `torrent-indexer-valkey` cache (`127.0.0.1:6379`, `128mb` LRU) and `FALLBACK_TITLE_ENABLED=true`. `prowlarr.preStart` installs `/var/lib/prowlarr/Definitions/Custom/torrent-indexer.yml` (defaulting missing sizes to `0 B` so Prowlarr does not drop sizeless releases) and `arr-reconcile.service` ensures `Torrent-Indexer BR` is enabled and synced to Radarr and Sonarr.

**2. Radarr / Sonarr Custom Formats:**
The pt-BR format is declarative: `modules/arr/services.nix` generates a local recyclarr `custom-formats` resource provider (`settings.yml` + one JSON) and both instances assign it to `All-in-One` and `[Anime] Remux-1080p`. The score (50) lives once, as `trash_scores.default` in that JSON; recyclarr applies it to every assigning profile.

To change the title matching, edit the `ReleaseTitleSpecification` regex there — not in the UI, which the next sync overwrites. The shipped pattern is `(?i)(?:^|[^a-z0-9])(dublado|dual[\W_]?(?:[aá]udio)|pt[\W_]?br)(?:$|[^a-z0-9])`. It replaces an earlier `\b`-anchored form that missed `Dual-Áudio`, `DUALÁUDIO` and `_DUBLADO_` (accented `Áudio`; `_` is a word character, so `\b` never fires).

Assigning a score alone does not force a preference; raise the profile's `min_format_score` if you want pt-BR releases to be required rather than merely preferred.

## 9. Music Discovery (Digarr)

Digarr (`modules/arr/digarr.nix`) is a native loopback music-discovery companion (`127.0.0.1:24086`, web UI at `https://digarr.aset.love` behind Authelia SSO via `X-Forwarded-User`). It runs on host PostgreSQL 18 (`/run/postgresql`, peer auth, backed up on the `backups` slot) with `DIGARR_ENCRYPTION_KEY` from `secrets.yaml` (`services.digarr.encryption_key`), `DIGARR_AI_TIMEOUT_SECONDS=600` for slow local `llama-cpp` batches (the package patches requests to disable model thinking, which otherwise exhausts the token budget before any answer), and `DIGARR_MEDIA_SERVER_ALLOW_LOCAL=true`.

`digarr-reconcile.service` ([reconcile.ts](../../../packages/digarr/reconcile.ts)) declaratively converges every local integration over loopback via `LoadCredential` on start, switch, and SOPS key rotation:

- **Lidarr:** server URL (`http://127.0.0.1:24686`), SOPS `arr/lidarr_api_key`, public UI link (`https://lidarr.aset.love`), and `Lidarr` destination target (`useServerConnection: true`).
- **Local AI:** `openai-compatible` against `http://127.0.0.1:11436/v1` (`qwen3.5-9b`).
- **Jellyfin:** resolves `yi`'s Jellyfin user ID and `Music` library ID live over `http://127.0.0.1:24096` (`services/jellyfin/api_key`) to wire both listening-history sync and the `Jellyfin` playlist destination target.
- **Soulseek (`slskd`):** `Soulseek (slskd)` destination target (`http://127.0.0.1:24530`, `services/slskd/api_key`), linked to the `Lidarr` target with download path `/persist/media/downloads/soulseek`.

Bootstrap:

1. Generate a 32-byte hex key (`openssl rand -hex 32`) and store it in `secrets.yaml` under `services.digarr.encryption_key`, then deploy `yifuwuqi` and `yirukou`.
1. Open `https://digarr.aset.love` — Authelia authenticates `yi` as admin (`PROXY_AUTH_ENABLED=true`) and every local integration is already wired. Approving an album monitors only that release in Lidarr so `soularr` grabs it without pulling a whole discography.

## 10. Podcasts (Pinepods)

Pinepods (`modules/services/media/pinepods.nix`) is a podcast catcher. It downloads other people's shows and does not publish any. It runs with its own Postgres and Valkey sidecars on an internal container network; state lives under `/var/lib/container-volumes/pinepods`, with downloaded podcasts stored in `/persist/media/podcasts`:

1. Open `https://pinepods.aset.love` and create the first admin account when prompted. Pinepods stays outside the Authelia gate so podcast and mobile clients can reach its API.
1. Import subscriptions via OPML (Settings → Import/Export) or add podcasts by search/RSS.
1. Configure automatic downloads or download specific episodes directly from the web interface.

## 11. Media Audit & Safe Removal (Forever-Seeding Setup)

Because `/persist/media/downloads/complete` and `/persist/media/{movies,tv,music,books}` sit on the same ext4 filesystem and `arr-reconcile` pins `copyUsingHardlinks = true`, imported torrents share inodes (`nlink = 2`) with zero duplicated disk space. qBittorrent intentionally has no seeding limits so torrents seed until manually removed; `downloads/soulseek/failed_imports` is auto-pruned after 14 days by `systemd-tmpfiles-clean.timer`.

Two host-bound CLIs from `yi.services.arr.cliPackage` automate inspection and safe removal:

- **`media-audit [--json]`** (runs as `yi`, read-only, zero secrets): scans `/persist/media` inodes and queries loopback qBittorrent to map every library folder to its exact torrent hash(es) and flag suspected copies, orphan torrents (`nlink = 1`, not in any library), untracked files in `downloads/complete`, and `downloads/soulseek` leftovers.
- **`media-rm <library-path> [--apply] [--keep-torrents] [--no-seerr]`** (dry-run by default; run via `su -` so it can read `/run/secrets/arr/*_api_key` and Seerr's `settings.json`): deletes the item + library files via its \*arr API, removes only qBittorrent torrents whose inodes belong exclusively to the removed item (protecting shared season/multi-item packs), and clears the Seerr media record. Jellyfin drops removed files automatically via `EnableRealtimeMonitor = true`.
- **`media-rm --orphan-torrent <hash-prefix-or-name> [--apply]`**: deletes a seeding torrent and its files only after proving zero inodes are hardlinked into any library.

If deleting manually via the web UIs instead of `media-rm`, only two steps are needed: delete the item (with files) in Radarr/Sonarr/Lidarr/Readarr (or **Manage -> Remove from Radarr/Sonarr** + **Clear Data** in Seerr), then delete the matching torrent + files in qBittorrent. Prowlarr, Bazarr, and Jellyfin never need manual cleanup.
