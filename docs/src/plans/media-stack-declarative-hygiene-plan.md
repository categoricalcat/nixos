# Media Stack Declarative Hygiene & Safe Removal

Status: Phases 1-5 complete and verified (2026-12-27); awaiting Phase 6 `(User)` activation and live disk cleanup on `yifuwuqi`.

## Objective

Fix live and configuration defects in the `yifuwuqi` media/Arr stack, declaratively enforce hardlink and deletion-hygiene invariants across Radarr/Sonarr/Lidarr/Readarr, and provide safe, tested `media-audit` and `media-rm` CLIs so manual media deletion is one command even while qBittorrent seeds forever.

## Current state

- Host `yifuwuqi` (`/dev/nvme0n1p2`, single ext4 filesystem `/`, 915 GiB total, 77 GiB free / 92% used):
  - `/persist/media` uses 317 GiB total on disk; all 24 imported torrents (177.56 GB) in qBittorrent are properly hardlinked into `/persist/media/movies` (2/2 files, 24.27 GB) and `/persist/media/tv` (120/135 files, 153.08 GB; remaining 15 files / 25.81 GB are `nlink=1` with torrents already removed). Zero duplicate copies exist in `movies/`, `tv/`, `books/`, or `podcasts/`.
  - One orphan torrent (`[VCB-Studio] K-ON!`, 129.35 GB, category `""`, ratio 3.64) sits in qBittorrent / `downloads/complete/` with `nlink=1` and no library entry.
  - `/persist/media/downloads/soulseek/` holds 2.76 GB (`nlink=1`): 1.06 GB in `failed_imports/` (never pruned by `soularr`) plus 1.70 GB across 4 album folders (`上出来 (2021)`, `3 (2017)`, `不出来 disc 01`, `不出来 disc 02`) duplicating `music/tricot`.
- Non-declarative / buggy configuration found in the checkout:
  - `modules/arr/reconcile.nix` and `packages/arr/app.ts` reconcile `rootfolder`, `downloadclient`, and `indexer`, but do not reconcile `config/mediamanagement` (`copyUsingHardlinks`, `deleteEmptyFolders`, `autoUnmonitorPreviouslyDownloaded{Movies,Episodes,Tracks,Books}`) or uniform qBittorrent categories for Radarr/Sonarr.
  - `modules/arr/slskd.nix` line 139 uses `"Z ${mediaDir}/downloads/soulseek 2775 root media - -"`, which recursively forces mode `2775` (setgid + executable) and `root:media` ownership onto regular audio files; line 101 sets `delete_searches = False` (upstream default `True`), and no cleanup rule prunes `failed_imports/`.
  - `users/accounts/default.nix` lines 17-26 omit `"media"` from `capabilityGroups`, so `yi` cannot write to `2775 root:media` directories under `/persist/media`.
  - `packages/arr/app.ts` lines 215-221 drop the mutation count returned by `reconcileLidarrLimeTorrents`; `packages/arr/reconcile.ts` lines 45-46 use a shallow `isTargets` guard (`isRecord(value["apps"])`) instead of validating nested fields fail-closed.
  - `docs/src/hosts/yifuwuqi.md` line 184 still labels Pinepods as "Podgrab".

## Decisions

- **Keep qBittorrent seeding forever**: Do not set ratio/time limits in `modules/arr/vpn.nix` and do not enable `removeCompletedDownloads`. Manual removal handles torrents explicitly.
- **Declarative Servarr Media Management**: Reconcile `config/mediamanagement` on all 4 Servarr apps via `arr-reconcile`, defining common keys (`copyUsingHardlinks = true`, `deleteEmptyFolders = true`) once in Nix and adding each app's verified unmonitor-deleted key (`autoUnmonitorPreviouslyDownloadedMovies`, `autoUnmonitorPreviouslyDownloadedEpisodes`, `autoUnmonitorPreviouslyDownloadedTracks`, `autoUnmonitorPreviouslyDownloadedBooks` — verified against upstream `MediaManagementConfigResource.cs` for Radarr/Sonarr v3 and Lidarr/Readarr v1). Also pin Radarr (`movieCategory = "radarr"`) and Sonarr (`tvCategory = "tv-sonarr"`) download client categories alongside Lidarr (`musicCategory = "music"`).
- **Pure functional core + explicit IO boundary (`packages/arr`)**:
  - Add pure `patchRecord(current, desired)` in `packages/arr/fields.ts` and `reconcileSingleton` in `packages/arr/servarr.ts`.
  - Add pure `packages/arr/media-graph.ts` operating on an explicit in-memory filesystem + torrent snapshot, consumed by `media-audit` (read-only, zero secrets, runs as `yi`, supports `--json`) and `media-rm` (dry-run default, `--apply` to mutate, root-only via `su -` for `/run/secrets/arr/*_api_key` and `${config.services.seerr.configDir}/settings.json`). Never embed secrets in `/nix/store`.
  - Expose wrapped `yi.services.arr.cliPackage` and install it explicitly in `hosts/yifuwuqi/services.nix`.
- **Zero-collateral torrent removal invariant**: Let `D` be the target inode set, `L_other` all other library inodes under `/persist/media/{movies,tv,music,books}`, and `T` a torrent's inode set. `media-rm` deletes torrent `T` iff `(T ∩ D ≠ ∅) ∧ (T ∩ L_other = ∅)`. Shared torrents (`T ∩ L_other ≠ ∅`) are reported as `keptSharedTorrents` and never deleted. `--orphan-torrent` requires `T ∩ (D ∪ L_other) = ∅`. Target paths must canonicalize strictly inside one of the 4 root folders.
- **Soulseek tmpfiles fix & 14-day `failed_imports/` auto-prune**: In `modules/arr/slskd.nix`, drop `"Z ${mediaDir}/downloads/soulseek 2775 root media - -"`, add `"e ${mediaDir}/downloads/soulseek/failed_imports 2775 root media 14d -"`, and set `delete_searches = True`.
- **Host-scoped `media` group for `yi`**: Add `"media"` to `capabilityGroups` in `users/accounts/default.nix`.
- **Verification rigor (`/fp-check` evidence ladder)**:
  - Type-checked: `tsc --noEmit` (`strictest.json`), Nix eval of `yifuwuqi` toplevel, `nixfmt`/`statix`/`deadnix`/`nixf-diagnose`, ESLint/treefmt.
  - Seeded property-tested (`node --test`, `mulberry32`): `patchRecord` idempotence/preservation/drift; `media-graph.ts` zero-collateral torrent selection, shared-torrent protection, orphan guard, path-containment rejection, deduplicated `reclaimedBytes`, and copy-vs-hardlink classification.
  - Integration-tested (`arr-vm` in `modules/arr/test.nix`): real Radarr/Sonarr/Lidarr/Readarr `config/mediamanagement` dirty-state convergence + idempotence, plus `media-audit` and `media-rm` (dry-run, `--apply`, shared-torrent protection) against real Radarr + qBittorrent in VM.
  - Live observation: user rebuilds `yifuwuqi`, runs `media-audit`, cleans up orphan/duplicate media, and verifies disk recovery.

## Phases

### 1. Persist plan and audit code baseline

- [x] `(AI)` Write this plan to `docs/src/plans/media-stack-declarative-hygiene-plan.md` and register with `git add -N`.
- [x] `(AI)` Check live `yifuwuqi` Nix evaluation baseline and confirm no other host declares `users.groups.media`. (`yifuwuqi` is the sole host with `users.groups.media`; baseline toplevel drvPath evaluated cleanly.)

### 2. Declarative Servarr Media Management and reconciler fixes

- [x] `(AI)` Extend `packages/arr/fields.ts` with pure `patchRecord` and `packages/arr/servarr.ts` with `reconcileSingleton`; upgrade `isTargets` in `packages/arr/reconcile.ts` to fail-closed `parseTargets`.
- [x] `(AI)` Update `packages/arr/app.ts` to reconcile `config/mediamanagement` on all 4 apps and fix `reconcileLidarrLimeTorrents` mutation accounting.
- [x] `(AI)` Update `modules/arr/reconcile.nix` to emit `mediaManagement` (shared `commonMediaManagement` + per-app unmonitor key) and Radarr/Sonarr/Readarr qBittorrent categories (`movieCategory = "radarr"`, `tvCategory = "tv-sonarr"`, `musicCategory = "readarr"`).
- [x] `(AI)` Add unit + seeded property tests in `packages/arr/fields.test.ts` and `packages/arr/reconcile.test.ts` (`packages.arr` built cleanly, 20/20 tests pass).

### 3. Build pure `media-graph`, `media-audit`, and `media-rm` CLIs

- [x] `(AI)` Implement pure `packages/arr/media-graph.ts` (`classifyMediaGraph`, `planRemoval`, path-containment and zero-collateral set invariants) and seeded property test suite `packages/arr/media-graph.test.ts`.
- [x] `(AI)` Implement thin IO entrypoints `packages/arr/media-audit.ts` and `packages/arr/media-rm.ts`, wire wrappers and `installCheckPhase` in `packages/arr/default.nix`, and add mocked CLI tests (`packages.arr` built cleanly, 24/24 tests pass).
- [x] `(AI)` Expose `yi.services.arr.cliPackage` in `modules/arr/module.nix` / `modules/arr/reconcile.nix` and install it in `hosts/yifuwuqi/services.nix`.

### 4. Fix `slskd` tmpfiles, `yi` media group, and docs

- [x] `(AI)` Fix `modules/arr/slskd.nix`: remove recursive `"Z ${mediaDir}/downloads/soulseek 2775 root media - -"`, add `"e ${mediaDir}/downloads/soulseek/failed_imports 2775 root media 14d -"`, and set `delete_searches = True`.
- [x] `(AI)` Add `"media"` to `capabilityGroups` in `users/accounts/default.nix`.
- [x] `(AI)` Fix stale "Podgrab" reference in `docs/src/hosts/yifuwuqi.md` and document declarative Media Management, `media-audit`, `media-rm`, 2-step UI deletion, and 14-day `failed_imports/` pruning in `docs/src/services/arr-stack.md`.

### 5. Automated verification (build, property tests, VM test, pre-commit)

- [x] `(AI)` Extend `arr-vm` in `modules/arr/test.nix` to test `config/mediamanagement` dirty-state convergence + idempotence across all 4 daemons, `media-audit`, and `media-rm` (dry-run, `--apply`, and shared-torrent protection).
- [x] `(AI)` Run `packages.arr` build + `tsc` + `node --test` (24/24 pass), `checks.x86_64-linux.arr-vm` (exit 0 in 75s), `nix eval .#nixosConfigurations.yifuwuqi.config.system.build.toplevel.drvPath`, `nix fmt -- --fail-on-change` (nixfmt + Prettier + ESLint), `deadnix --fail`, `statix check`, `nixf-diagnose`, and git status audit.

### 6. Activate and reclaim live disk space on `yifuwuqi`

- [ ] `(User)` Review diff, commit, and rebuild `yifuwuqi` (`su -` then `nh os switch /home/yi/the.files/nixos`).
- [ ] `(User)` Verify `systemctl status arr-reconcile.service`, confirm `id yi` includes `media` (after fresh login), and run `media-audit` as `yi`.
- [ ] `(User)` Reclaim ~132 GB on `yifuwuqi`: remove `[VCB-Studio] K-ON!` (129.35 GB) via `media-rm --orphan-torrent ...` (dry-run then `--apply` under `su -`), remove the 4 duplicate `tricot` dirs and old `failed_imports/` in `/persist/media/downloads/soulseek/` (and fix residual `2775` modes on any kept files with `chmod 0664`), then verify `df -h /persist/media` and `media-audit`.

## Rollout order

1. Land Phases 1-5 unstaged in the checkout and verify all local unit, property, eval, and `arr-vm` checks pass.
1. User reviews, commits, and activates on `yifuwuqi` (only host with `yi.services.arr.enable = true` and `users.groups.media`).
1. User runs `media-audit` and performs live cleanup of the 129.35 GB orphan torrent and 2.76 GB `downloads/soulseek/` leftovers.
1. Observe `arr-reconcile.service` logs and `systemd-tmpfiles-clean.timer` after activation; delete plan file only once all phases are verified.

## Open questions

- Readarr qBittorrent category field name (`bookCategory` vs `musicCategory`): inspect Readarr's `downloadclient/schema` in `arr-vm` during Phase 2 before pinning a category for Readarr; omit Readarr category pinning if unnecessary.
- Whether `media-rm` should also support deleting a single Lidarr album or Sonarr season subfolder (rather than whole artist/series) in v1, or fail closed to top-level movie/series/artist/author entries first and expand only if needed.
