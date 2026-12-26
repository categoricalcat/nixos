# Hydra to Forgejo Actions Matrix CI Migration Plan

Status: In progress (Phases 1–2 implemented and verified; awaiting Phase 3 live cutover and Phase 4 stateful cleanup).

## Objective

Replace Hydra (`hydra-server`, `hydra-evaluator`, `hydra-queue-runner`, `hydra-builder`, `hydra-ws`, `hydra-notify`, custom Rust `store-transfer` patches, and `hydra` PostgreSQL DB) with **Forgejo Actions matrix builds + native Nix `ssh-ng` distributed builds (`yitaishi` preferred, `yifuwuqi` fallback)** while preserving:

1. **Split per-job CI logs via Forgejo Actions matrix** (`fail-fast: false`, organized per job, never one monolithic log).
1. **Isolated Ed25519-signed Harmonia binary cache** (`nix-cache.aset.love`, `/var/lib/nix-cache/db.sqlite`, GC roots retaining last 3 runs per branch + rollback baseline).
1. **Zero-compilation exact-SHA CD gate** (`ci/deploy.sh`, `max-jobs 0`, `builders ""`, `nix store verify --sigs-needed 1`, `.drv` transfer for `vulnix`, `yifuwuqi` activated last).
1. **Confinement & automation** (`audit`, `auto-maintenance.sh` Git-free `bwrap` sandbox, `PR Check` status context).

## Current state

- `yifuwuqi` runs Hydra's unstable Rust queue-runner/builder (`hydra-queue-runner-0-unstable-2026-12-21` / `hydra-builder-0-unstable-2026-12-21`) with ~600 lines of custom Rust patches (`modules/services/ci/hydra/store-transfer-deadlock.patch`, `store-transfer-upload-timeout.patch`), ~12 Hydra systemd units/timers, a dedicated `hydra` PostgreSQL DB, 3 Hydra VM tests, and >2,600 LOC of glue in `packages/hydra-bridge/`.
- Observed failure modes on eval 60 (`f2f4bf3`):
  - `store-transfer` stalls (`600s`–`1200s` per retry) from `yitaishi` when `yifuwuqi` hits `min-free` auto-GC (`gc.lock`) or cgroup pressure, amplified by `http2_adaptive_window(true)` (`stream_window == conn_window`) and unserialized `BuildResult` uploads.
  - `BuildLog` `GoAway(too_many_data_frames, ENHANCE_YOUR_CALM)` connection resets and 115 s slow PostgreSQL `sqlx::query` stalls.
  - Shared per-`.drv` log files let retries overwrite prior failure logs (observed on `prowlarr-3.2.1.5871`).
  - `packages/hydra-bridge/` carries 6 remaining edge-case bugs (mid-build WS disconnect log loss, `fetchFailedSteps` swallowing 5xx, `startedAtSec` eval race, missing partial-eval `errormsg`, unretried `triggerJobset`, 300 m timeout tie).
- Existing building blocks already in place:
  - Host Nix is C++ Nix `2.35.6` (`pkgs.nix`), and `pkgs.nix-eval-jobs` (`2.36.0`) / `pkgs.nix-fast-build` (`2.1.0`) are in locked `nixpkgs` (already used by `pr-check` in `.forgejo/workflows/ci.yml:44-56` and `ci/auto-maintenance.sh:51`).
  - Native SSH distributed builds (`modules/distributed-builds.nix`) already wire `yifuwuqi` → `ssh-ng://nix-builder@yitaishi` with pinned PQ host keys (`speedFactor = 360`, `maxJobs = 16`, `fallback = true`).
  - `packages/hydra-bridge/cache.ts:1-269` (recursive SQLite CTE isolated-DB sync + GC root reconciliation) and `deploy-gate.ts:124-258` (`nix store verify`) carry no Hydra API coupling (only tiny pure utility imports from `./hydra.ts`: `compareCodeUnit`, `assertHttpUrl`, `isRecord`, `areRecordsEqual`, `trimTrailingSlash`, to extract before deleting `hydra.ts`).
- Known non-Hydra prerequisites / couplings verified in audit:
  - `modules/distributed-builds.nix:88` appends `sshHostConfig` with `lib.mkAfter`, placing `Host yitaishi` (`ConnectTimeout 3`) **after** `Host *` (`ConnectTimeout 10`, `ServerAliveInterval 60 * 5 = 300s`, `RequestTTY yes`) from `users/assets/dotfiles/ssh/config:1-20` (interpolated at `modules/services/identity/ssh/default.nix:161`).
  - `hosts/yifuwuqi/oom.nix:36-40` caps `forgejo-runner-yifuwuqi.service` at `MemoryHigh = "4G"` / `MemoryMax = "6G"`, below the observed 8.7–9.3 GiB RSS peak for full `.#hydraJobs` eval (`docs/src/plans/yifuwuqi-oom-plan.md:14-15`).
  - `nix.settings.keep-outputs = true` and `keep-derivations = true` currently come **only** from upstream `services.hydra` (`nixpkgs/.../hydra/default.nix:920-922`); dropping Hydra without moving them into the standalone cache module breaks `ci/deploy.sh:280-292` (`push_derivers` → `vulnix`).
  - `/var/lib/nix-cache` and `/nix/var/nix/gcroots/hydra-cache` are owned by `hydra:hydra` (`modules/services/ci/hydra/coordinator.nix:344-345`); disabling `services.hydra` removes that UID/GID.
  - `modules/hardening/contract.nix:120-134` (`hardening-completeness`) rejects stale `upstreamAllowlist` rows in `modules/hardening/default.nix:239-248,307`.
  - `ci/auto-maintenance.sh:130` checks commit status context prefix `integrates / PR Check (pull_request`.
  - `docs/src/plans/ser10-max-onboarding-plan.md` Phases 3 & 5 assume Hydra and will simplify once this migration completes.

## Decisions

### 1. Target CI/CD pipeline (Forgejo Actions matrix + Harmonia)

```text
Push (main, develop) / PR / workflow_dispatch
 ├── audit (Audit): flake-checker + trivy fs
 ├── eval (Eval): flock(eval.lock) → ci-bridge eval
 │     • nix-eval-jobs --flake .#hydraJobs --workers 2 --max-memory-size 4608
 │       --check-cache-status --gc-roots-dir /nix/var/nix/gcroots/ci-runs/<run-key>
 │     • best-effort local pre-substitution (--max-jobs 0 --builders "") for upstream-cached paths
 │     • filter matrix strictly on local /nix/var/nix/db/db.sqlite validity (drvPath + all outputs)
 │     • write /var/lib/nix-builder/ci-runs/<run-key>/manifest.json
 │     • emit compact matrix JSON [{"job","drvPath"}] for uncached jobs only
 ├── build (Build ${{ matrix.job }}, needs: eval, fail-fast: false, max-parallel: 6)
 │     • ci-bridge build --run-key ... --job ... --drv ...
 │     • probe yitaishi (2s TCP/SSH-banner check to 100.69.0.4:24212, 15s cached;
 │       no root SSH key needed by unprivileged nix-builder):
 │       - online:  nix build -L --out-link <run-gcroots>/out-<job> '<drv>^*'
 │                  (offloads via ssh-ng; retries local once on SSH drop)
 │       - offline: acquire 1 of 2 flock slots (local-slot-{0,1}.lock) →
 │                  nix build -L --option builders "" --option max-jobs 1 ...
 │     • print `nix log <failed-drv>` on shared-dep failure so each matrix log is self-contained
 │     • record /var/lib/nix-builder/ci-runs/<run-key>/results/<job>.json
 ├── publish (Publish Cache, needs: [eval, build], push/dispatch on main|develop ONLY, !cancelled())
 │     • runs for build.result in (success, failure, skipped) when eval==success
 │     • flock(/var/lib/nix-cache/.publish.lock) → ci-bridge publish:
 │       1. verify every succeeded job's drvPath + outputs in /nix/var/nix/db/db.sqlite
 │       2. retain newest 3 runs/branch + latest all-checks-green run/branch in ledger.json
 │       3. create new GC roots in /nix/var/nix/gcroots/nix-cache/ FIRST
 │       4. atomic single-tx CTE sync into /var/lib/nix-cache/db.sqlite (journal_mode=DELETE)
 │       5. atomic temp+fsync+rename of /var/lib/nix-cache/ledger.json
 │       6. prune expired GC roots and /nix/var/nix/gcroots/ci-runs/<run-key>
 └── pr-check (PR Check, needs: [audit, eval, build], if: always() && !cancelled())
       • single stable terminal gate for branch protection & ci/auto-maintenance.sh:130
```

### 2. Core invariants

- **I1 (Cache isolation):** `publish` runs only on `main`/`develop` pushes or manual dispatch (enforced in both `.forgejo/workflows/ci.yml` and `ci-bridge publish`). PRs, `auto-maintenance`, and ad-hoc local store paths never enter `/var/lib/nix-cache/db.sqlite`.
- **I2 (Crash-safe publish):** Exclusive `flock(/var/lib/nix-cache/.publish.lock)` + strict order (create GC roots → sync `db.sqlite` → rename `ledger.json` → prune old roots) prevents concurrent `main`/`develop` races and mid-sync GC deletion.
- **I3 (Mid-CI GC safety):** `eval` pins `.drv`s and reused local `outPath`s under `/nix/var/nix/gcroots/ci-runs/<run-key>` (`tmpfiles` auto-reaps stale dirs >24 h), so weekly `nh-clean` cannot evict in-flight run inputs.
- **I4 (Evaluator serialization & RAM):** Shared `flock(/var/lib/nix-builder/eval.lock)` across `ci-bridge eval` and outer `ci/auto-maintenance.sh` `verify()`. Once Hydra's 10G/12G evaluator and services leave `yifuwuqi`, raise `forgejo-runner-yifuwuqi` to `MemoryHigh = "9G"` / `MemoryMax = "11G"` and `nix-daemon` to `MemoryHigh = "8G"` / `MemoryMax = "10G"`, with `yifuwuqi.nixBuild.maxJobs = 2` (2 local slots × `cores = 4` = 8 threads).
- **I5 (Fast offline fallback):** Move `modules/distributed-builds.nix:88` `sshHostConfig` to `lib.mkBefore` scoped under `Match User nix-builder Host ${name}` with `BatchMode yes`, `RequestTTY no`, `ConnectTimeout 3`, `ConnectionAttempts 1`, `ServerAliveInterval 15`, `ServerAliveCountMax 2` (~30 s mid-build drop detection, zero `User nix-builder` leak to interactive `ssh yitaishi`).
- **I6 (Zero-build CD parity):** `ci-bridge resolve-cd` preserves every pure check of `decideDeploy()` against `/var/lib/nix-cache/ledger.json` (clean Git HEAD, exact repo + 40-hex SHA, multi-run agreement, non-empty all-green non-host checks, per-host `nixos-<host>` + `deploy-<host>` `drvPath`/`outPath` match, `nix store verify --sigs-needed 1` with `max-jobs 0`, `builders ""`, `substituters ""`).
- **I7 (Schema & `.drv` retention):** Keep flake output name `flake.hydraJobs` (`nix/ci.nix`, standard Nix flake schema, avoids `unknown flake output` warning and churn in `ci/auto-maintenance.sh` / `nix/checks/unit/default.nix`). Set `nix.settings.keep-outputs = true; keep-derivations = true;` in the standalone `modules/services/ci/nix-cache.nix`.

### 3. Surface-area inventory (Delete vs Keep/Simplify)

- **Delete (Hydra-only):**
  - `modules/services/ci/hydra/{builder.nix,store-transfer.nix,store-transfer-deadlock.patch,store-transfer-upload-timeout.patch}` and lines `1-322` of `coordinator.nix`.
  - `hosts/yifuwuqi/services.nix:43,87-90,225` (`yi.services.hydra`, `/var/lib/hydra` disk-usage), `hosts/yitaishi/services.nix:13,16` (`hydra/builder.nix`), `nix/hosts.nix:66`.
  - `modules/addresses/hosts.nix:29-34,41-42,51-52,255-269` (`yifuwuqi.services.hydra` and Hydra-only `buildDirAvailThreshold`/`storeAvailThreshold` — auto-drops `hydra.aset.love` edge/local vhosts and `chrome-webapp-hydra`).
  - `modules/services/ingress/nginx/local-ingress.nix:61-81` (`/ws` override), `modules/services/observe/monitoring/prometheus.nix:155,164-172` (`./rules/hydra.yml` + `hydra-queue-runner`/`hydra-notify` scrapes), `modules/services/observe/monitoring/rules/hydra.yml:4-24`, `modules/services/observe/monitoring/dashboards/systemd-units.nix:8,10`, `modules/services/observe/homepage/default.nix:58`.
  - `modules/services/ci/forgejo-runner.nix:108,158-160,197-198` (replace `config.yi.services.hydra.package` with `ci-bridge`, drop `HYDRA_INTERNAL_URL`/`HYDRA_WS_INTERNAL_URL`), `nix/packages.nix:20`, `nix/devshell.nix:343`.
  - `modules/hardening/default.nix:89,239-248,307` (10 `hydra-*` rows on `yifuwuqi`, `hydra-builder` on `yitaishi`).
  - `packages/hydra-bridge/{hydra,status,live-log}.ts` and `{hydra,status}.test.ts` (extract shared utils used by `cache.ts`/`deploy-gate.ts` first).
  - `secrets/.secrets.example.yaml:19-22` (`tokens/hydra-*`) and `secrets/secrets.yaml` keys post-cutover.
  - `nix/checks/eval/hydra.nix` + `nix/checks/eval/default.nix:48` (split surviving `nix-cache` + runner checks into `nix/checks/eval/ci.nix`), `nix/checks/vm/hydra-{ci,cache,cd,common}*.nix` + `nix/checks/vm/default.nix:13-34` (replaced by Hydra-free equivalents).
- **Keep & Rename/Simplify:**
  - Extract `modules/services/ci/hydra/coordinator.nix:323-425` → `modules/services/ci/nix-cache.nix` (`nix-builder:nix-builder` ownership via `d /var/lib/nix-cache 0755 nix-builder nix-builder -`, `Z /var/lib/nix-cache - nix-builder nix-builder -` so `db.sqlite`/`ledger.json` keep non-executable modes, plus `d /nix/var/nix/gcroots/nix-cache 0755 nix-builder nix-builder -` and `d /nix/var/nix/gcroots/ci-runs 0755 nix-builder nix-builder -`; `nix-cache-init.service`; `keep-outputs`/`keep-derivations`).
  - Move `modules/services/ci/hydra/cache-client.nix` → `modules/services/ci/nix-cache-client.nix` (update `modules/nix-settings.nix:22`).
  - Rename `secrets/scripts/ci/ensure-hydra-keys.sh` → `secrets/scripts/ci/ensure-nix-cache-key.sh` (keep lines `105-128` for `keys/nix-cache-signing` + `secrets/keys/nix-cache.pub`, strip `tokens/hydra-*`; update `secrets/default.nix:33,91-103,204`).
  - Rename `modules/services/observe/monitoring/rules/hydra.yml` → `rules/nix-cache.yml` (keep `NixCacheDown`).
  - Rename `packages/hydra-bridge/` → `packages/ci-bridge/` (reuse `cache.ts` + `deploy-gate.ts`; add `eval.ts`, `build.ts`, `publish.ts`, tests).
  - Update `secrets/test.nix` (`dr-recovery` VM test) to reference `ci-bridge` and `nix-cache-init`.
  - Keep `modules/addresses/hosts.nix:270-281` (`nix-cache.aset.love`), `hosts/yifuwuqi/services.nix:91,226`, `secrets/keys/nix-cache.pub`, `.forgejo/workflows/cd.yml`.

### 4. Hosts, compatibility, and acceptance checks

- **Hosts touched:** `yifuwuqi` (direct: drop Hydra, enable standalone `nix-cache.nix`, update `forgejo-runner`, `distributed-builds`, `oom.nix`, monitoring/ingress/hardening), `yitaishi` (direct: drop `hydra/builder.nix` & `store-transfer.nix`; indirect: drop `chrome-webapp-hydra`), `yirukou` (indirect: drop `hydra.aset.love` edge vhost; `nix-cache.aset.love` unchanged), `yixiaoqing` (indirect: drop `chrome-webapp-hydra`), `yichuang` (indirect: `nix-cache-client.nix` path move).
- **Compatibility:** `nix-cache.aset.love` URL, port (`24209`), Ed25519 key, and `/var/lib/nix-cache/db.sqlite` path stay unchanged across cutover. Because old `ci/deploy.sh` depends on Hydra and `.#hydra-bridge`, cutover uses operator `nh os switch` / `deploy` once before resuming `cd.yml`.
- **Acceptance checks:**
  - *Eval contracts:* `nix/checks/eval/ci.nix` (`keep-outputs`/`keep-derivations`, Harmonia isolated DB, `Match User nix-builder` ordering before `Host *`, runner `hostPackages` including `gnutar`/`nix-eval-jobs`/`ci-bridge`), plus `hardening-completeness`, `crypto-ssh`, `auth-gate`, `ingress-allowlist`, `deploy-registry`, `docs-registry-sync`.
  - *Unit / property tests:* `packages/ci-bridge` (`cache.test.ts`, `deploy-gate.test.ts` with 100-shuffle order-invariance, `eval.test.ts`, `publish.test.ts`).
  - *Rendered artifacts:* `ssh -G -l nix-builder yitaishi` (`connecttimeout 3`, `serveraliveinterval 15`, `requesttty no`) vs `ssh -G yi@yitaishi` (`connecttimeout 10`), and dry-run `nix-eval-jobs --flake .#hydraJobs --workers 2 --max-memory-size 4608 --check-cache-status`.
  - *VM tests:* `dr-recovery`, `ci-distributed-build`, `ci-cache`, `ci-cd`.
  - *Live observation:* Full push CI matrix (with `yitaishi` online AND offline fallback test) → `publish` → `cd.yml` `dry` + `switch` with zero compilation.

## Phases

### Phase 1 — Build `packages/ci-bridge` & standalone `nix-cache.nix` (additive)

- [x] `(AI)` Create `packages/ci-bridge/` reusing `cache.ts` (`initEmptyCacheDatabase`, `syncIsolatedCacheDatabase`, split additive `ensureGcRoots` + final `pruneGcRoots` for I2) and `deploy-gate.ts` (`verifyCacheClosure`, `decideDeploy` adapted to `ledger.json`), adding `eval` (`--shallow-cache-status`, `--keep-going` pre-substitution, TOCTOU-safe GC root pin + re-check), `build` (serialized 15s-cached TCP/SSH-banner probe + 2-slot `flock` local fallback + `nix log` for failed shared deps), and `publish` (`flock`, atomic roots → SQLite → ledger → prune) plus 22 unit/property tests.
- [x] `(AI)` Create `modules/services/ci/nix-cache.nix` (standalone Harmonia + `nix-cache-init` + `tmpfiles` `d`/`Z -` ownership for `/var/lib/nix-cache`, `/nix/var/nix/gcroots/{nix-cache,ci-runs}`, and `/var/lib/nix-builder/{ci-runs,locks}` + `keep-outputs`/`keep-derivations`) and move `cache-client.nix` → `modules/services/ci/nix-cache-client.nix`.
- [x] `(AI)` Fix `modules/distributed-builds.nix:88` (`lib.mkBefore` + `Match User nix-builder Host ${name}`, `ServerAliveInterval 15`, `ServerAliveCountMax 2`, `BatchMode yes`, `RequestTTY no`) and verify `ssh -G` + `crypto-ssh`.
- [x] `(AI)` Add `pkgs.nix-eval-jobs` (and `ci-bridge`) to `modules/services/ci/forgejo-runner.nix` `hostPackages` and derive `REMOTE_BUILDER_PROBES` from `modules/addresses/hosts.nix`; add shared `eval.lock` wrapping `ci/auto-maintenance.sh` `verify()` (closing FD `9>&-` before `bwrap`).
- [x] `(AI)` Run `packages/ci-bridge` tests, `nix fmt -- --fail-on-change`, and targeted evals.

### Phase 2 — Cut over workflows, CD, hosts, checks, and docs (remove Hydra)

- [x] `(AI)` Rewrite `.forgejo/workflows/ci.yml` (`audit`, `eval`, `build` matrix with `max-parallel: 6` & `fail-fast: false`, `publish` on `main`/`develop`, terminal `pr-check`) and update `ci/deploy.sh` to invoke `ci-bridge resolve-cd --ledger /var/lib/nix-cache/ledger.json`.
- [x] `(AI)` Remove all Hydra-only files and references listed in Decisions §3 (`modules/services/ci/hydra/`, `hosts/{yifuwuqi,yitaishi}/services.nix`, `modules/addresses/hosts.nix`, `local-ingress.nix`, `prometheus.nix`, `rules/nix-cache.yml`, `dashboards/systemd-units.nix`, `homepage`, `hardening/default.nix`, `secrets/scripts/ci/ensure-nix-cache-key.sh`, `secrets/.secrets.example.yaml`, `packages/hydra-bridge/`).
- [x] `(AI)` Reallocate `hosts/yifuwuqi/oom.nix` caps (`forgejo-runner-yifuwuqi` `9G/11G`, `nix-daemon` `8G/10G`); keep `yifuwuqi.nixBuild.maxJobs = 2` in `modules/addresses/hosts.nix`.
- [x] `(AI)` Replace `nix/checks/eval/hydra.nix` with `nix/checks/eval/ci.nix`, update `secrets/test.nix` (`dr-recovery`), replace `hydra-{ci,cache,cd}-test.nix` with `ci-{distributed-build,cache,cd}-test.nix`, update docs (`ci-cd.md`, `ci-cache.md`, `nix-build-cache.md`, `secrets.md`, `dns-and-proxy.md`, `hosts/{yifuwuqi,yichuang}.md`, `bootstrap-runbook.md`, `ser10-max-onboarding-plan.md`), and refresh `docs/src/generated/services.md`.
- [x] `(AI)` Run full verification: `treefmt`, `nix flake check --no-build`, `contracts`, `nix-unit-tests`, `docs`, `docs-links`, `docs-registry-sync`, `dr-recovery`, `ci-distributed-build`, `ci-cache`, `ci-cd`.

### Phase 3 — Live cutover & verification

- [ ] `(User)` Commit and activate via operator lane (since old `cd.yml` requires Hydra): `su -`, `nh os switch /home/yi/the.files/nixos` on `yifuwuqi`, then `deploy .#yirukou .#yitaishi .#yixiaoqing`.
- [ ] `(User)` Restart `forgejo-runner-yifuwuqi.service` while idle (`restartIfChanged = false`), verify `ssh -G -l nix-builder yitaishi`, and verify `https://nix-cache.aset.love/nix-cache-info` stays `200 OK`.
- [ ] `(User)` Push / dispatch `.forgejo/workflows/ci.yml` on `develop`; verify split matrix logs, `yitaishi` offload, `publish` updating `/var/lib/nix-cache/{db.sqlite,ledger.json}` and `/nix/var/nix/gcroots/nix-cache/`, and `.forgejo/workflows/cd.yml` `dry` + `switch` passing with zero compilation.
- [ ] `(User)` Test offline fallback: run a matrix build while `yitaishi` is offline and confirm fast fallback (`ConnectTimeout 3`) and bounded 2-slot local build memory on `yifuwuqi`.

### Phase 4 — Post-cutover stateful cleanup (after 1 green CI+CD cycle)

- [ ] `(User)` On `yifuwuqi` as `root`: remove `/nix/var/nix/gcroots/hydra-cache` and `/nix/var/nix/gcroots/hydra`, delete `/var/lib/hydra` (avoids `cve-scan.sh` unowned-file alert), drop PostgreSQL DB & role `hydra` (`runuser -u postgres -- dropdb hydra && runuser -u postgres -- dropuser hydra`), delete `/var/backup/postgresql/hydra.sql*`, and run `nh clean all`.
- [ ] `(User)` On `yitaishi` as `root`: check `/nix/var/nix/gcroots/` for stale `hydra-builder` roots.
- [ ] `(User)` In Forgejo UI (`yi/nixos` → Settings → Webhooks): delete the Hydra Gitea webhook (`http://127.0.0.1:24204/api/push-gitea`).
- [ ] `(User)` Remove `tokens/hydra-{builder,webhook,admin-password,trigger-password}` from `secrets/secrets.yaml`, run `nix run .#secrets`, and sync `/persist/keys/sops/secrets.yaml` to `yitaishi`.
- [ ] `(AI)` Retire this plan once all phases are verified.

## Rollout order

1. Phase 1 (`ci-bridge`, standalone `nix-cache.nix`, SSH `Match User nix-builder` fix, unit tests) verified locally before touching Hydra.
1. Phase 2 (workflow/CD cutover, Hydra removal, OOM reallocation, eval/VM checks, docs) verified green in full `nix flake check` + VM tests.
1. Phase 3 operator activation (`yifuwuqi` switch → `yirukou` → `yitaishi` → `yixiaoqing` → restart `forgejo-runner-yifuwuqi`), then live CI matrix + `publish` + `cd.yml` verification (with `yitaishi` online and offline).
1. Phase 4 stateful Hydra cleanup on `yifuwuqi`, `yitaishi`, Forgejo webhooks, and `secrets/secrets.yaml` only after Phase 3 passes end-to-end.

## Open questions

Resolved for Phases 1–2 using all recommended defaults:

- **`flake.hydraJobs` attribute name:** Kept `flake.hydraJobs`.
- **Package rename:** Renamed `packages/hydra-bridge` → `packages/ci-bridge`.
- **Partial-failure publishing:** Preserved per-host isolation (publish succeeded jobs on `main`/`develop` while failed non-host checks still block CD for all hosts).
- **Matrix parallelism:** `max-parallel: 6` with 2-slot `flock` local fallback.
- **Cleanup timing:** Keep `/var/lib/hydra` and `hydra` PostgreSQL DB dormant until Phase 3 passes end-to-end (Phase 4 cleanup).
