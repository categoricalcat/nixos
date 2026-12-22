# CI/CD Pipeline & Actions Runners

This document details the automated continuous integration, Hydra build scheduling, signed binary cache publication, and zero-compilation deployment pipeline running on `yifuwuqi` and `yitaishi`.

______________________________________________________________________

## 1. Pipeline Architecture

```text
┌─────────────────────────────────────────────────────────────┐
│                   Git Push / Manual Trigger                 │
│             (to main, develop, or workflow_dispatch)        │
└──────────────────────────────┬──────────────────────────────┘
                               │
           ┌───────────────────┴───────────────────┐
           ▼                                       ▼
┌─────────────────────────┐             ┌─────────────────────┐
│ Forgejo Job: Audit      │             │ Forgejo Job: Eval   │
│ • flake-checker         │             │ • eval attrNames    │
│ • trivy fs (HIGH/CRIT)  │             │ • hydra-bridge      │
└─────────────────────────┘             │   trigger & wait    │
                                        └──────────┬──────────┘
                                                   │
┌──────────────────────────────────────────────────▼──────────┐
│            Hydra Coordinator (`yifuwuqi`, :24204)           │
│  • Single scheduler for all committed Nix CI (`hydraJobs`)  │
│  • Evaluates locked flake (`2` workers, `4608 MiB` each)    │
│  • Dispatches gRPC builds over Tailscale (`:24205`):        │
│    - `yitaishi` preferred (`speedFactor: 360`, 16 jobs, kvm)│
│    - `yifuwuqi` local fallback (`speedFactor: 240`, 16 jobs)│
│  • Retains last 3 evaluations per branch (`keepnr = 3`)     │
└──────────────────────────────┬──────────────────────────────┘
                               │
┌──────────────────────────────▼──────────────────────────────┐
│     Isolated Signed Harmonia Cache (`nix-cache.aset.love`)  │
│  • `hydra-cache-sync.timer` indexes retained CI closures +  │
│    `.drv`s from host Nix DB (read-only CTE) into            │
│    `/var/lib/nix-cache/db.sqlite` & reconciles GC roots     │
│  • Signs `.narinfo`s with `keys/nix-cache-signing`          │
└──────────────────────────────┬──────────────────────────────┘
                               │ (manual workflow_dispatch)
┌──────────────────────────────▼──────────────────────────────┐
│           Manual CD (`cd.yml` → `ci/deploy.sh`)             │
│  • `hydra-bridge resolve-cd`: verifies exact SHA eval,      │
│    matching `nixos-<host>` + `deploy-<host>` drv/out paths, │
│    and `nix store verify` of the signed cache closure       │
│  • Zero compilation (`max-jobs 0`, `builders ""`)           │
│  • Per-host isolation, `yifuwuqi` activated last            │
└─────────────────────────────────────────────────────────────┘
```

______________________________________________________________________

## 2. Forgejo Workflow Specification (`.forgejo/workflows/ci.yml`)

The CI workflow runs on pushes and pull requests to `main` and `develop`, and manual `workflow_dispatch`:

- **Concurrency**: Groups runs by `ci-${{ github.ref }}`; a newer run cancels the older one on every ref except `main`. A cancelled commit may never get a Hydra evaluation, and then `cd.yml` cannot deploy it.
- **`audit` (`Audit`)**: Runs `flake-checker` and `trivy fs --severity CRITICAL,HIGH` using the runner's `hostPackages` and local Trivy cache under `/var/lib/nix-builder/trivy-cache`.
- **`pr-check` (`PR Check`, pull requests only)**: Runs `nix-fast-build --flake .#hydraJobs` on the runner, without Hydra; evaluating `hydraJobs` also evaluates the contracts.
- **`eval` (`Eval`, not on pull requests)**:
  - Lists declared job names from the clean checkout (`nix eval --json .#hydraJobs --apply builtins.attrNames` — all `checks`, 5 `nixos-<host>` systems, 4 `deploy-<host>` activatable wrappers, and 3 `shell-<name>` devShells).
  - Triggers Hydra over loopback via `hydra-bridge trigger --username forgejo-trigger` (scoped strictly to the `eval-jobset` Hydra role via `/run/secrets/tokens/hydra-trigger-password`).
  - Awaits the exact-SHA evaluation via `hydra-bridge wait --eval-only --expected-jobs` and verifies all declared jobs exist. The matrix uses `watch_builds` (`job`, `id`), listing known failures first, then new successes and pending builds. Reused successes are skipped; an empty list starts no watchers.
- **`build` (`Build <job> #<id>`)**:
  - Each matrix job runs `hydra-bridge watch-build --build-id <id>` with its own log, status and 300-minute timeout. It streams live over WebSocket when possible and fetches the recorded log if no live output arrived. A failure leaves sibling jobs running (`fail-fast: false`).
  - `max-parallel: 6` requests up to six watchers per matrix on the eight-slot runner. This leaves room for audit or CD if enforced, without reserving slots. Watchers do no checkout, evaluation or compilation; Hydra schedules builds independently.

______________________________________________________________________

## 3. Hydra Coordinator & Builders (`modules/services/ci/hydra/`)

- **Coordinator (`modules/services/ci/hydra/coordinator.nix`, `yifuwuqi`)**:
  - `hydra-server` (`127.0.0.1:24204`), `hydra-ws` (`127.0.0.1:24207`), `hydra-queue-runner` (REST `127.0.0.1:24206`, gRPC `100.69.0.6:24205` with bearer-token auth and firewall restricted strictly to `yitaishi`), `hydra-evaluator` (`max_concurrent_evals = 1`, `evaluator_workers = 2`, `evaluator_max_memory_size = 4608`, `MemoryHigh = 10G`, `MemoryMax = 12G`), `hydra-notify` (`127.0.0.1:24208` metrics), and `postgresqlBackup-hydra.timer`.
  - Declarative bootstrap: `hydra-bootstrap-admin` reconciles `admin` and `forgejo-trigger` (`eval-jobset` only) from SOPS; `hydra-sync-jobsets` reconciles project `nixos` and `main`/`develop` flake jobsets (`keepnr = 3`, `checkinterval = 0`).
  - Isolated Harmonia cache (`127.0.0.1:24209`): reads only `/var/lib/nix-cache/db.sqlite` maintained by `hydra-cache-sync.timer` (recursive SQLite CTE over read-only `/nix/var/nix/db/db.sqlite`), never signing arbitrary host store paths.
- **Builders**:
  - `yifuwuqi` local `hydra-builder` (`speedFactor: 240`, `maxJobs: 16`, `kvm`, 5% store/build-dir thresholds).
  - `yitaishi` remote `hydra-builder` (`modules/services/ci/hydra/builder.nix`, `speedFactor: 360`, `maxJobs: 16`, `kvm`, 5% store/build-dir thresholds), preferred over Tailscale gRPC when online; if offline, builds fall back cleanly to `yifuwuqi`.
  - The 5% thresholds are explicit: Hydra's 10% default is ~91 GiB on `yifuwuqi`'s 915 GiB root, which the live rooted store plus `/persist` media can make unreachable. `yifuwuqi`'s queue runner still stops at `minimumDiskFree = 20` GiB; `yitaishi` has no queue runner, so its 5% root threshold is its only floor.

______________________________________________________________________

## 4. Self-Hosted Runners Configuration

### 4.1 Forgejo Native Runner (`modules/services/ci/forgejo-runner.nix`)

- **Instance**: `forgejo-runner-yifuwuqi` running on `yifuwuqi` as `nix-builder:nogroup` (`labels = ["native:host"]`, `capacity = 8`, `restartIfChanged = false`).
- **Server Connection**: `http://127.0.0.1:24200` (on-host loopback; `https://forgejo.aset.love` sits behind Authelia).
- **Environment**: Injects `HYDRA_INTERNAL_URL = "http://127.0.0.1:24204"` and `NIX_CACHE_INTERNAL_URL = "http://127.0.0.1:24209"`, plus `hydra-bridge`, `deploy-rs`, `dix`, `flake-checker`, `trivy`, and `nix-fast-build` (used by `PR Check` and `ci/auto-maintenance.sh`'s Git-free `bwrap` sandbox verification).
- **Sandboxing Policy**: Untrusted auto-maintenance verification and AI repair drop privileges via `/run/wrappers/bin/drop-to-none` into a `bubblewrap` mount namespace without access to `/var/lib/nix-builder/.ssh/id_deploy`, `/run/secrets/tokens/hydra-trigger-password`, or `nix-daemon` `trusted-users`, and `nftables` (`sandbox-egress`) keeps `none` and `nixbld` off private networks (see [Auto-Maintenance Bot](auto-maintenance.md)).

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
- **Hydra Signed Cache Gate**: `ci/deploy.sh` resolves one per-run result keyed by `(repository, revision, host)` via `hydra-bridge resolve-cd`:
  - Requires a clean Git revision and matching succeeded `nixos-<host>` + `deploy-<host>` jobs in Hydra with exact `drvPath` and output path parity against the checkout.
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
- `packages/hydra-bridge/`
- `modules/services/ci/hydra/{coordinator,builder,cache-client}.nix`
- `modules/services/ci/forgejo-runner.nix`
