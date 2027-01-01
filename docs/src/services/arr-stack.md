# Arr Stack Setup Guide

Use this guide to verify the declarative stack on `yifuwuqi`, review exceptions and recover from interrupted operations. `yirukou` provides the authenticated edge.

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

## 2. Verify libraries

Inspect the active apps' root folders after reconciliation. They should match the paths in [appSpecs](../../../modules/arr/reconcile.nix). Correct managed paths in Nix. The CLI scans the books library for shared files even when Readarr is disabled.

## 3. Verify qBittorrent

The Nix-built image runs `qbittorrent-nox` as the qBittorrent user with the media group. The nixpkgs lock controls its version. Podman loads each new image locally and joins the Gluetun container's network namespace. Only Gluetun publishes the WebUI. Torrent traffic remains bound to `tun0`.

Before switching from LinuxServer, run `nix build --no-link .#checks.x86_64-linux.arr-vm`. Compare the live qBittorrent and libtorrent versions in Help → About with the target versions (5.3.2 and 2.1.3 for this lock). Record the torrent count, categories and sample save paths. Check free space for both images and the Nix closure. Keep the existing profile and download mounts in place. No backup is created.

After switching, compare the network namespace IDs of the Gluetun and qBittorrent processes with the host. Both containers must share one namespace distinct from the host. Confirm `tun0` in Advanced settings, the forwarded port and the recorded torrents before adding downloads. Stop qBittorrent if isolation fails or the list is empty. Keep the original profile intact and investigate before restarting. Reverting the system generation does not undo profile writes.

The host and container both use WebUI port `24080`. The proxy hostname and local listener names are allowed. Port validation rejects a mismatched Host port. [Upstream host check](https://github.com/qbittorrent/qBittorrent/blob/master/src/webui/webapplication.cpp)

Check that unauthenticated browser access reaches Authelia, authenticated access works, and the local apps can reach the client. Loopback and the container bridge gateway remain trusted for automation. Restrict local access accordingly. Check that the default and incomplete paths are under `/persist/media/downloads`. Keep the Gluetun interface binding and verify recovery after a scheduled restart.

## 4. Verify download clients

Inspect each app's client and category after `arr-reconcile.service` runs. The service manages them. Resolve duplicate registrations explicitly before making further changes.

## 5. Prowlarr configuration

Check `arr-sync-check.service` separately after a sync request. The check follows the command ID and checks downstream indexers. A successful submission alone does not establish completion. Keep manually managed instances distinct from the canonical name and endpoint. An ownership conflict requires review.

**Indexers reconciled declaratively (`arr-reconcile.service`):**

- **Local indexers (no FlareSolverr):**
  - `BitMagnet` (`http://127.0.0.1:24333/torznab`, `modules/arr/bitmagnet.nix`) — self-hosted DHT crawler built from `pkgs.bitmagnet` sharing Gluetun's ProtonVPN namespace (`HTTP_SERVER_OPTIONS=torznab`, `TMDB_ENABLED=false`, `CLASSIFIER_DELETE_XXX=true`, `DHT_CRAWLER_SCALING_FACTOR=2`), backed by an air-gapped (`--network=none`) PostgreSQL 18 sidecar over `/run/bitmagnet-pg` with a daily `bitmagnet-prune.timer` checking a 3 GiB database target. The job can finish over target and report failure. Check socket readiness, free space and lock contention before retrying
  - `Torrent-Indexer BR` (`torrent-indexer`, `http://127.0.0.1:24181/`) — local container scraping Brazilian public trackers for pt-BR content (uses FlareSolverr internally inside Gluetun's netns)
- **Custom Cardigann (`/var/lib/prowlarr/Definitions/Custom/`, tagged `flaresolverr`):**
  - `EXT Torrents` (`extto`, `https://extto.org/`) — Meilisearch JSON aggregator with IMDb ID search
- **Native C# (built into Prowlarr, tagged `flaresolverr`):** `Knaben` (JSON meta-search across all 4 apps, including cached RuTracker hits without login), `SubsPlease` (seasonal anime JSON API), `TorrentsCSV` (JSON search API; category `8000` only, no RSS)
- **Upstream Cardigann (all remote indexers tagged `flaresolverr`):** `YTS` (movies JSON API + IMDb search), `nekoBT` (anonymous Torznab anime + `tvdbid` / `ptbr` sub tags), `Internet Archive` (archival books/audio/movies JSON API), `Shana Project` (anime fansub aggregator), `Nipponsei` (Japanese/anime OSTs), `showRSS` (TV RSS feed), `PandaCD` (Creative Commons FLAC/MP3/Opus Torznab), `1337x`, `Uindex`, `TorrentDownload`, `Torrent Downloads`
- **Additional UI-managed indexers:** The Pirate Bay, Nyaa.si, and LimeTorrents remain untouched by `arr-reconcile`.
- **Category `8000 (Other)` note:** `TorrentsCSV` emits only category `8000`; it works in Prowlarr search immediately, and only syncs to an `*arr` app if `8000` is added to that app's Sync Categories in Prowlarr.
- **Pruned / excluded indexers:** `arr-reconcile` automatically removes `EZTV` (`eztv`/`eztvl`, removed upstream 2026-12-27 as malware, `Jackett@b1ef9a67`), `EBookBay` (`ebb.la` TLS mismatch), and `FileMood` (hard HTTP 429 Turnstile).

**FlareSolverr:** `arr-reconcile` ensures a `flaresolverr` tag exists in Prowlarr, attaches it to the `FlareSolverr` proxy (`http://127.0.0.1:24191/`, host publish of the gluetun mapping `24191:8191`), and tags every remote public indexer above (Prowlarr only routes a request through FlareSolverr when `CloudFlareDetectionService.IsCloudflareProtected` detects an actual 403/503 Cloudflare challenge; unchallenged responses incur zero proxy overhead, while local loopback indexers `BitMagnet` and `Torrent-Indexer BR` stay untagged). `modules/arr/vpn.nix` patches `pkgs.flaresolverr` with `flaresolverr-turnstile.patch` (`FlareSolverr/FlareSolverr#1841`) to click Cloudflare's delayed Turnstile checkbox via CDP instead of premature Tab presses. `torrent-indexer` shares the gluetun namespace, so it reaches FlareSolverr at `http://127.0.0.1:8191` via `FLARESOLVERR_ADDRESS` (set in `modules/arr/services.nix`).

The Lidarr exception for LimeTorrents is managed by the reconciler when that Prowlarr registration exists. Review stale entries by identity before removing anything.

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

The shared filesystem supports hardlinks. Check actual device and inode identity before assuming an import used them. The dashboard measures allocated space with a single traversal of the media root. Directory totals overlap. The audit estimates logical file size over its configured roots and excludes incomplete qBittorrent downloads.

- `media-audit --json` reports links, untracked files, suspected copies, incomplete evidence and orphan candidates. Equal sizes alone cannot establish duplication. A failed scan invalidates cleanup.
- `media-rm <library-item-directory>` and `media-rm --orphan-torrent <hash>` preview the operation. Review the exact item and every affected download before adding `--apply`. Use `--keep-torrents` for a library-only removal or `--no-seerr` to leave request state alone.
- The planner checks completion, ownership and hardlinks. The CLI checks the qBittorrent file list and revalidates before deletion. A retained link or ambiguous ownership can block cleanup. Concurrent changes remain possible across independent APIs.
- Keep the private record printed before apply. Run `media-rm --recover <record.jsonl>` with its basename as the same user. This reads the record and current download inventory without deleting anything. Compare the recorded IDs in Arr and Seerr with current records. A pending request may already have succeeded. Never repeat a step on the strength of a timeout. Verify remaining files and run a new dry-run only for confirmed outstanding work. If a library item is already gone, review remaining torrents by full hash individually. A journal cannot recover deleted files.

## 12. Monitoring and optional controls

`arr-drift.timer` checks every 15 minutes. `arr-audit.timer` checks every 12 hours. The drift job uses `arr-reconcile --dry-run` through the configured unit with its targets and credentials. A normal reconciliation can refresh masked fields even with zero detected changes. Check failed units, missing measurements and stale results before acting on counts. Queue age describes only entries in the first 100 that supply an added timestamp. The root space warning starts below 10% for 15 minutes.

Set the following under `yi.services.arr` only after checking the deployment.

- `services.qbittorrent.restrictDownloads` mounts only `downloads` alongside configuration, as one mount so completion moves stay renames (this includes `downloads/soulseek`). Check every saved content path and category override first. Confirm a representative resume and import. Disable the restriction again if legacy paths are inaccessible.
- `services.qbittorrent.reserveBytes` defaults to zero. Choose a reserve using peak growth and maintenance needs. The minute timer pauses active downloads below that reserve and resumes recorded stops at 125% of it. Review the stop record when intervening manually. This is a sampled control, not a quota.
- `services.jellyfin.metricsCredential` accepts the runtime file path for a Jellyfin API credential. With Seerr enabled, the catalog timer polls every 15 minutes. Latency starts at request creation for approved non-4K requests created since monitoring began. The first poll with full Seerr availability and matching Jellyfin media type and TMDB ID ends the interval. Series matching relies on Seerr for completeness. Pending and excluded requests are counted separately. English and Portuguese coverage counts each movie or episode once per language, including embedded and external tracks. Unknown stream metadata is counted separately and remains in the eligible denominator.

## 13. Readarr and rollback

[Readarr is retired upstream](https://github.com/Readarr/Readarr/blob/develop/README.md), leaving its official metadata server offline. The registry switch `readarrEnabled` in [addresses.nix](../../../modules/addresses.nix) is `false`, which stops the service, prunes the canonical managed Readarr application in Prowlarr via `arr-reconcile`, and drops the reverse-proxy vhost. `/var/lib/readarr` and `/persist/media/books` are retained.

| Option                                                                                                                                 | NixOS / locked `nixpkgs`                                                        | Portuguese metadata                                                                          | eBooks & audiobooks                                                              | Automation & migration                                                                                                                                                    | Trade-offs                                                                                                                   |
| -------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| Readarr + [`rreading-glasses`](https://github.com/blampe/rreading-glasses) / [`Bookshelf`](https://github.com/pennydreadful/bookshelf) | `services.readarr` in nixpkgs; `rreading-glasses` & `Bookshelf` are Docker-only | Relies on Goodreads (often noisy) or Hardcover                                               | Goodreads tag keeps existing DB; separate instance per media type in `Bookshelf` | Keeps Prowlarr + qBittorrent; Hardcover requires a fresh DB                                                                                                               | `rreading-glasses` hosted proxy or extra Postgres; container divergence from native unit                                     |
| [`Chaptarr`](https://github.com/Chaptarr/chaptarr)                                                                                     | Container-only (no nixpkgs package)                                             | Language metadata profiles; own `api2.chaptarr.com` pipeline                                 | Single instance for eBooks + M4B/MP3 audiobooks + `m4b-tool`                     | Prowlarr + \*arr download clients; optional Postgres; incompatible with Readarr metadata                                                                                  | Marked beta (AI-assisted); slower match rates in [`FORKS.md`](https://github.com/blampe/rreading-glasses/blob/main/FORKS.md) |
| [`BookOrbit`](https://bookorbit.app/) ([BookLore](https://github.com/booklore-app/booklore) successor)                                 | Docker + Postgres (`pgvector`) only                                             | 12 providers (incl. Kobo country/language, Google Books, Audible region) + external adapters | Built-in eBook/PDF/comic/audiobook readers, Kobo/KOReader sync                   | [Book Radar](https://bookorbit.app/book-requests/) Prowlarr/qBittorrent; [Migration wizard](https://bookorbit.app/migration/) for BookLore/ABS/CWA (no Readarr DB import) | Requires Docker stack; manual initial setup compared to declarative Servarr                                                  |
| [`Audiobookshelf`](https://github.com/advplyr/audiobookshelf)                                                                          | Native `services.audiobookshelf` (`3.0.1` in nixpkgs)                           | Weblate UI + local OPF/NFO/audio tags + Audnexus/Google Books/custom providers               | Audiobook-first (chapters, M4B merge); basic EPUB/PDF/CBZ reader                 | Local watcher + manual/API quick-match; no Prowlarr/qBittorrent release grabber                                                                                           | Great native player/library on NixOS, but does not replace indexer automation                                                |
| [`Calibre`](https://calibre-ebook.com/) + [`Calibre-Web`](https://github.com/janeczku/calibre-web)                                     | Native `services.calibre-server` (`9.17.0`) & `services.calibre-web` (`0.6.28`) | Multilingual UI (20+ locales) & Calibre metadata plugins                                     | eBook-focused (`ebook-convert`, OPDS, Kobo sync)                                 | Manual library ingest/lookup; no Prowlarr/torrent or audiobook tracking                                                                                                   | Native NixOS eBook stack, weak for audiobooks and hands-off \*arr acquisition                                                |

Before adopting any replacement over isolated Readarr, run a trial only against a **restored copy** of the state directory and a non-production sample library (never live `/var/lib/readarr` or `/persist/media/books`):

1. Test Portuguese (`pt-BR` / `pt`) titles, accented author/book names, multiple editions, EPUBs, and multi-part M4B audiobooks end to end.
1. Record and compare work/book IDs, total item/file counts, normalized filesystem paths, and release/client assignments against the baseline before moving traffic.
1. Keep `readarr` isolated (no shared DB writes, no Prowlarr auto-deletion) until the trial passes; if it fails, stop the trial unit and remove its temporary state copy.

For rollback, stop further rollout, keep `/var/lib/readarr` and the Jellyfin books library intact, restore `readarrEnabled = true` if disabled, and select the previous known-good configuration on each affected host. Recheck authentication, client paths, and Prowlarr/qBittorrent imports. Reverting Nix configuration cannot recover deleted files.
