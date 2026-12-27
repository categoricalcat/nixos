# CI/CD Pipeline & Actions Runners

This document details the automated continuous integration, Forgejo Actions matrix scheduling, `ssh-ng` distributed builds, signed binary cache publication, and zero-compilation deployment pipeline running on `yifuwuqi` and `yitaishi`.

______________________________________________________________________

## 1. Pipeline Architecture

```text
┌─────────────────────────────────────────────────────────────┐
│        Git Push / Pull Request / Manual Dispatch            │
│            (main, develop, PRs, workflow_dispatch)          │
└──────────────────────────────┬──────────────────────────────┘
                               │
           ┌───────────────────┴───────────────────┐
           ▼                                       ▼
┌─────────────────────────┐             ┌─────────────────────┐
│ Forgejo Job: Audit      │             │ Forgejo Job: Eval   │
│ • flake-checker         │             │ • flock(eval.lock)  │
│ • trivy fs (HIGH/CRIT)  │             │ • ci-bridge eval    │
└─────────────────────────┘             │   (nix-eval-jobs,   │
                                        │   pre-substitute,   │
                                        │   pin run gcroots)  │
                                        └──────────┬──────────┘
                                                   │ compact matrix JSON
┌──────────────────────────────────────────────────▼──────────┐
│     Forgejo Matrix: Build <job> (`fail-fast: false`, ×6)    │
│  • `ci-bridge build` probes `yitaishi` SSH banner (15s TTL) │
│    - online:  `nix build -L` offloads via `ssh-ng`          │
│               (`yitaishi` preferred, 16 jobs, kvm)          │
│    - offline: 2-slot `flock` fallback (`builders ""`,       │
│               `max-jobs 1` on `yifuwuqi`)                   │
│  • Prints `nix log <failed-drv>` on shared-dep failures     │
└──────────────────────────────┬──────────────────────────────┘
                               │ (push / dispatch on main|develop ONLY)
┌──────────────────────────────▼──────────────────────────────┐
│    Forgejo Job: Publish Cache → Harmonia (`nix-cache`)      │
│  • `flock(.publish.lock)` → `ci-bridge publish`:            │
│    1. add new GC roots in `/nix/var/nix/gcroots/nix-cache`  │
│    2. atomic single-tx CTE sync to `/var/lib/nix-cache/db`  │
│    3. atomic rename of `/var/lib/nix-cache/ledger.json`     │
│    4. prune expired roots + per-run gcroots                 │
│  • Retains newest 3 runs/branch + latest all-green baseline │
│  • Signs `.narinfo`s with `keys/nix-cache-signing`          │
└──────────────────────────────┬──────────────────────────────┘
                               │ (manual workflow_dispatch)
┌──────────────────────────────▼──────────────────────────────┐
│           Manual CD (`cd.yml` → `ci/deploy.sh`)             │
│  • `ci-bridge resolve-cd`: verifies exact SHA ledger run,   │
│    all non-host checks green, matching `nixos-<host>` +     │
│    `deploy-<host>` drv/out paths, and `nix store verify`    │
│  • Zero compilation (`max-jobs 0`, `builders ""`)           │
│  • Per-host isolation, `yifuwuqi` activated last            │
└─────────────────────────────────────────────────────────────┘
```

______________________________________________________________________

## 2. Forgejo Workflow Specification (`.forgejo/workflows/ci.yml`)

The CI workflow runs on pushes and pull requests to `main` and `develop`, and manual `workflow_dispatch`:

- **Concurrency**: Groups runs by `ci-${{ github.ref }}`; a newer run cancels the older one on every ref except `main`.
- **`audit` (`Audit`)**: Runs `flake-checker` and `trivy fs --severity CRITICAL,HIGH` using the runner's `hostPackages` and local Trivy cache under `/var/lib/nix-builder/trivy-cache`.
- **`eval` (`Eval`)**:
  - Acquires shared `/var/lib/nix-builder/eval.lock` (shared with `ci/auto-maintenance.sh` `verify()`) and runs `nix-eval-jobs --flake .#hydraJobs --workers 2 --max-memory-size 4608 --check-cache-status --shallow-cache-status --gc-roots-dir /nix/var/nix/gcroots/ci-runs/<run-key>`.
  - Best-effort pre-substitutes upstream-cached outputs (`--keep-going --option max-jobs 0 --option builders ""`), pins reused local outputs into per-run GC roots, filters strictly on `/nix/var/nix/db/db.sqlite` validity, writes `/var/lib/nix-builder/ci-runs/<run-key>/manifest.json` (pairing any uncached `deploy-<host>` onto its uncached `nixos-<host>` entry via `after`), and emits compact matrix JSON (`[{"job"}]`, or a 1-item `all cached` sentinel when empty so Forgejo never deadlocks downstream `needs: [..., build]` jobs).
- **`build` (`Build (<job>)`)**:
  - Each uncached matrix item gets its own log, status, and 300-minute timeout (`fail-fast: false`, `max-parallel: 6`). When `nixos-<host>` succeeds and carries a paired `deploy-<host>` in `manifest.json`, a follow-up `Build deploy wrapper` step builds `deploy-<host>` immediately in the same job (avoiding duplicate slots and keeping OS build logs under `nixos-<host>`; standalone `deploy-<host>` edits when `nixos-<host>` is cached still run directly).
  - `ci-bridge build` checks a 15s-cached TCP/SSH-banner probe for `yitaishi`: when online, runs `nix build -L` (offloading via `ssh-ng://nix-builder@yitaishi`, retrying locally once on an SSH transport drop); when offline, acquires 1 of 2 `flock` slots (`local-slot-{0,1}.lock`) and runs locally with `--option builders "" --option max-jobs 1`.
  - Records `/var/lib/nix-builder/ci-runs/<run-key>/results/<job>.json` and prints `nix log` for failed shared dependencies.
- **`publish` (`Publish Cache`, pushes/dispatches on `main`/`develop` only)**:
  - Runs even on partial host failures (when `eval == success`) so healthy hosts stay deployable while failed non-host checks still block CD. Never runs on pull requests.
  - Under `flock(/var/lib/nix-cache/.publish.lock)`, verifies every succeeded job in `/nix/var/nix/db/db.sqlite`, retains the newest 3 runs per branch plus the latest all-checks-green baseline, adds new GC roots first, atomically updates `/var/lib/nix-cache/db.sqlite` and `/var/lib/nix-cache/ledger.json`, then prunes expired roots.
- **`pr-check` (`PR Check`)**:
  - Single stable terminal status gate (`needs: [audit, eval, build]`, `if: always() && !cancelled()`) for branch protection and `ci/auto-maintenance.sh`.

______________________________________________________________________

## 3. Isolated Harmonia Binary Cache (`modules/services/ci/nix-cache.nix`)

- **Cache Daemon (`yifuwuqi`, `127.0.0.1:24209`)**: `services.harmonia.cache` serves only `/var/lib/nix-cache/db.sqlite` (read-only), signed with `keys/nix-cache-signing`, behind `yifuwuqi`'s local ingress (`nix-cache.aset.love`).
- **Bootstrap & Retention**: `nix-cache-init.service` runs `ci-bridge init-cache` before `harmonia.service` so cold boots always have a valid schema; `nix.settings.keep-outputs = true` and `keep-derivations = true` retain `.drv` closures for `vulnix`.
- **Ownership**: `systemd-tmpfiles` maintains `nix-builder:nix-builder` ownership on `/var/lib/nix-cache`, `/nix/var/nix/gcroots/nix-cache`, `/nix/var/nix/gcroots/ci-runs` (1d auto-reap), and `/var/lib/nix-builder/{ci-runs,locks}`.

______________________________________________________________________

## 4. Self-Hosted Runners Configuration

### 4.1 Forgejo Native Runner (`modules/services/ci/forgejo-runner.nix`)

- **Instance**: `forgejo-runner-yifuwuqi` running on `yifuwuqi` as `nix-builder:nogroup` (`labels = ["native:host"]`, `capacity = 8`, `restartIfChanged = false`, `MemoryHigh = 9G` / `MemoryMax = 11G`).
- **Server Connection**: `http://127.0.0.1:24200` (on-host loopback; `https://forgejo.aset.love` sits behind Authelia).
- **Environment**: Injects `NIX_CACHE_INTERNAL_URL = "http://127.0.0.1:24209"` and `REMOTE_BUILDER_PROBES` (derived from `modules/addresses/hosts.nix`), plus `ci-bridge`, `nix-eval-jobs`, `nix-fast-build`, `deploy-rs`, `dix`, `flake-checker`, and `trivy`.
- **Sandboxing Policy**: Untrusted auto-maintenance verification and AI repair drop privileges via `/run/wrappers/bin/drop-to-none` into a `bubblewrap` mount namespace without access to `/var/lib/nix-builder/.ssh/id_deploy`, `/var/lib/nix-cache`, or `nix-daemon` `trusted-users`, and `nftables` (`sandbox-egress`) keeps `none` and `nixbld` off private networks (see [Auto-Maintenance Bot](auto-maintenance.md)).

______________________________________________________________________

## 5. Gang Deployment & CI/CD Deployment Key (`.forgejo/workflows/cd.yml`)

The automated gang deployment pipeline runs via `deploy-rs` on Forgejo Actions using `ci/deploy.sh`.

### 5.1 Identity & Security Model

- **Runner Identity**: `nix-builder:nogroup` on `yifuwuqi`.
- **Private Key**: SOPS delivers a dedicated `mldsa44-ed25519` key to `/var/lib/nix-builder/.ssh/id_deploy` (`0400 nix-builder:nogroup`).
- **Public Key**: Registered in `secrets/keys.nix` as `keys.ci.deployPublicKey` and authorized in `users.users.root.openssh.authorizedKeys.keys` gang-wide.
- **Least Privilege**: The CI deployment key is **not** an age recipient in `.sops.yaml` / `sopsAgeRecipients`. CI can activate configurations via `deploy-rs`, but cannot decrypt SOPS secrets or read host keys.
- **Operator Lane**: Operator deployment remains root-only (`su -` then `deploy`) via `/persist/keys/ssh/ssh_host_mldsa44_ed25519_key`.

### 5.2 Rollout & Safety

- **Multi-host Batch Deployments**: The manual dispatch modal provides checkboxes for `yixiaoqing`, `yitaishi`, `yifuwuqi`, `yirukou`, and `all`. Interactive terminal runs without arguments open an `fzf -m` selector.
- **Per-host Failure Isolation**: `ci/deploy.sh` runs each host in its own errexit subshell. A host blocked by preflight or activation is skipped without blocking remaining hosts. Whatever the selection order, hosts go `yixiaoqing`, `yitaishi`, `yirukou` (edge router), then `yifuwuqi` (runner). `dry` and `diff` run the hosts concurrently and print one log per host in that order; `switch`/`boot` stay serial. SSH connects time out after 10s.
- **Signed Cache & Ledger Gate**: `ci/deploy.sh` resolves one per-run result keyed by `(repository, revision, host)` via `ci-bridge resolve-cd`:
  - Requires a clean Git revision and matching run(s) in `/var/lib/nix-cache/ledger.json` with all non-host checks green and succeeded `nixos-<host>` + `deploy-<host>` jobs matching exact `drvPath` and output paths.
  - Verifies the full transitive closure on `http://127.0.0.1:24209` with `nix store verify --no-contents --sigs-needed 1` against `secrets/keys/nix-cache.pub`.
  - Never compiles during CD (`--option max-jobs 0 --option builders "" --option narinfo-cache-negative-ttl 0`).
- **`dry` (Dry-run & Diff)**: Substitutes the signed toplevel from Harmonia, copies to remote targets, runs `switch-to-configuration dry-activate`, and prints `dix diff`.
- **`switch` / `boot`**: Substitutes both `deploy-<host>` wrapper and `nixos-<host>` toplevel with builds disabled, activates via `deploy --skip-checks --no-progress` (`magicRollback` enabled). After every activation it pushes the `.drv` closures so `vulnix` sees nixpkgs patch metadata.
- **Generation Sync**: deploy-rs registers the raw toplevel in `/nix/var/nix/profiles/system` and keeps `activatable-*` wrappers in `/nix/var/nix/profiles/deploy-rs` (avoiding Lanzaboote's `system-*-link` enumeration).

______________________________________________________________________

## 6. Key Source Files

- `.forgejo/workflows/ci.yml`
- `.forgejo/workflows/cd.yml`
- `nix/ci.nix`
- `nix/deploy.nix`
- `ci/deploy.sh`
- `ci/lib.sh`
- `packages/ci-bridge/`
- `modules/services/ci/nix-cache.nix`
- `modules/services/ci/nix-cache-client.nix`
- `modules/services/ci/forgejo-runner.nix`
- `modules/distributed-builds.nix`
