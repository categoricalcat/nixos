# CI/CD Pipeline & Actions Runners

This document details the automated continuous integration, parallel compilation, and binary cache publishing pipeline running on self-hosted Forgejo and GitHub Actions runners.

______________________________________________________________________

## 1. Pipeline Architecture

```text
┌─────────────────────────────────────────────────────────────┐
│                      Git Push / PR Event                    │
│             (to main, develop, or workflow_dispatch)        │
└──────────────────────────────┬──────────────────────────────┘
                               │
┌──────────────────────────────▼──────────────────────────────┐
│           Job 1: Eval (`ci/build.sh eval`, flock)           │
│  1. Read speedFactor weights & SSH topology from registry   │
│  2. Probe yitaishi (Tailscale :24212)                       │
│     ├── Online: archive flake to yitaishi, split .#hydraJobs│
│     │   by tier + speedFactor ratio (360:240 = 3:2), eval   │
│     │   in parallel (yitaishi via setpriv + local), pull    │
│     │   missing .drvs                                       │
│     └── Offline/drop: fall back to 100% local nix-eval-jobs │
│  3. Verify every isCached output against loopback Attic;    │
│     push any missing `.drv` closures to Attic (one by one)  │
│  4. Emit uncached/errored attr list as dynamic matrix JSON  │
└──────────────────────────────┬──────────────────────────────┘
                               │
┌──────────────────────────────▼──────────────────────────────┐
│     Job 2: Build (<item>) — per-item matrix, fail-fast off  │
│  • Thin `nix build <drv>^*` per uncached item (no re-eval,  │
│    no checkout, clean logs with `--option log-lines 200`)   │
│  • Uses /etc/nix/machines when yitaishi is online; local    │
│    only (`--option builders ""`) when offline               │
│  • Pushes each passing item's outputs (and `.drv` if GC'd)  │
│    to Attic independently                                   │
└──────────────────────────────┬──────────────────────────────┘
                               │ (always after eval)
┌──────────────────────────────▼──────────────────────────────┐
│        Job 3: Finalize & GC roots (`ci/build.sh finalize`)  │
│  • Pin /var/lib/nix-builder/gcroots/<ref>/ for every built/ │
│    cached hydraJobs output on develop / auto-maintenance    │
│  • Print per-item Eval/Result table (run dir kept 24h so    │
│    Forgejo "Re-run failed jobs" works)                      │
└─────────────────────────────────────────────────────────────┘
```

______________________________________________________________________

## 2. Forgejo Workflow Specification (`.forgejo/workflows/ci.yml`)

The primary CI pipeline runs on Forgejo Actions as a three-stage DAG:

- **Triggers**: Pushes to `main` and `develop`, pull requests, and manual `workflow_dispatch`.
- **Concurrency**: Groups runs by `ci-${{ github.ref }}` and cancels superseded in-progress runs on feature branches / PRs (preserving runs on `main` and `develop`).
- **Stage 1 — `eval` (`Eval`)**: Restricted on `pull_request` events to same-repository branches opened by `yi` or `auto-maintenance`, and executes the host-provisioned store binary `ci-build eval` (`modules/services/forgejo-runner.nix`, never `./ci/build.sh` from the checked-out worktree) on `yifuwuqi` under `flock /var/lib/nix-builder/ci-eval.lock` so concurrent workflow runs never multiply evaluation RAM.
  - Jobs (`nix/ci.nix`): all `checks` (`treefmt`, `contracts`, `docs*`, `secrets-leak`, `ai-gate`, `sillytavern-*`, `package-<name>`, `yijia`, VM tests), plus `nixos-<host>` and `shell-<name>`. (`pre-commit.check.enable` is disabled because `treefmt` and `secrets-leak` already run as dedicated checks, and `docs-generated` is covered by `docs-registry-sync`.)
  - Distributed evaluation: when `yitaishi` is reachable, `ci/build.sh eval` tiers attributes by evaluation weight (`contracts`, `nixos-*`, `shell-*`/HM checks, light checks/packages), partitions them via smooth weighted round-robin using `hosts.<host>.nixBuild.speedFactor` (`360:240` = `3:2`), archives the flake to `yitaishi`, and evaluates both slices in parallel (`yitaishi` over the Tailscale CI lane, dropping to `nix-builder` via `setpriv` + local `nix-eval-jobs`). Remote output sets are verified for exact attribute bijection, every `isCached == true` output (both remote and local) is re-checked against `yifuwuqi`'s loopback Attic so outputs sitting only in a local store or upstream substituter still get pushed to Attic, and every evaluated `.drv` closure missing from Attic is pulled (if remote) and pushed to Attic one `.drv` at a time (staying under `atticd`'s 2 MiB body cap). Temporary eval GC roots live inside `$RUN_DIR/eval-gcroots` (outside `/var/lib/nix-builder/gcroots/*/*`) so `attic-closure-keeper` only sees output roots. If `yitaishi` is offline or drops mid-eval, evaluation falls back transparently to 100% local `yifuwuqi`.
  - Eval-error isolation: `eval` exits `0` when individual attributes fail to evaluate, recording the trace in `$RUN_DIR/jobs.jsonl` and queuing the attribute into the build matrix so it turns red in its own job without blocking unaffected targets (Forgejo drops outputs of failed jobs).
- **Stage 2 — `build` (`Build (<item>)`)**: Dynamic matrix (`fail-fast: false`) over uncached or errored items only (skipped via `if: needs.eval.outputs.has_items == 'true'` when everything is cached). Each job runs without `actions/checkout`, builds only its pre-evaluated `<drvPath>^*`, streams clean progress without `-L` (`--option log-lines 200` + `nix log` on failure), and pushes its outputs (plus `.drv` if absent from Attic) immediately using an ephemeral `XDG_CONFIG_HOME` wiped on exit.
- **Stage 3 — `finalize` (`Finalize & GC roots`)**: Runs after `eval` + `build` (`!cancelled() && needs.eval.result == 'success'`). Updates `/var/lib/nix-builder/gcroots/<ref>/` for every `built`/`cached` `.#hydraJobs` output (hosts, shells, packages, checks, and VM tests) on `develop` and `bot/auto-maintenance` — pruning stale links for removed attrs — so `attic-closure-keeper` keeps all of them alive across Attic's 3-day GC window, and prints the per-item `Eval` / `Result` table. Run state and eval `.drv` roots stay inside `$RUN_DIR` for 24 hours (pruned by `eval`) so Forgejo "Re-run failed jobs" works without re-evaluating.

______________________________________________________________________

## 3. Remote Eval & Builder Probing (`ci/build.sh`)

Both evaluation and build stages probe `yitaishi` over Tailscale (`hosts.yitaishi.network.tailscale.ipv4.host` on `hosts.yitaishi.ssh.listenPort`, 2-second TCP timeout):

1. **Remote Eval**: Reuses the Tailscale CI SSH key (`/var/lib/nix-builder/.ssh/id_ed25519`, same lane as `ci/deploy.sh`), immediately dropping privileges to unprivileged `nix-builder` via `setpriv` on `yitaishi` to run `nix-eval-jobs --flake path:...?lastModified=...&narHash=...&rev=...#hydraJobs --select ...` (installed on `remoteBuilder` hosts by `modules/distributed-builds.nix`). Passing `lastModified`/`narHash`/`rev` preserves exact `etc-nix-registry.json` parity with `git+file` checkouts so `cd.yml`'s Attic gate matches.
1. **Remote Build Offload**: When `yitaishi` is reachable, `nix build` uses `/etc/nix/machines` directly (generated from `modules/distributed-builds.nix` with `maxJobs = 16`, `speedFactor = 360`). When unreachable, `ci/build.sh build` passes `--option builders ""` so builds run locally on `yifuwuqi` without per-derivation connect timeouts.

______________________________________________________________________

## 4. Self-Hosted Runners Configuration

### 4.1 Forgejo Native Runner (`modules/services/forgejo-runner.nix`)

- **Instance**: `forgejo-runner-yifuwuqi` running on `yifuwuqi`.
- **Server Connection**: `http://127.0.0.1:24200` — the runner is on-host and its startup `Declare` is fatal, so registration must not depend on the proxy chain. Jobs clone from the same loopback URL (`actions/checkout` `github-server-url`), because `https://forgejo.aset.love` sits behind the Authelia gate and a non-browser client cannot pass it.
- **Labels & Concurrency**: `["native:host"]` with `runner.capacity = 4`. Matrix `build` jobs are thin `nix build <drv>` clients (sharing `nix-daemon`'s build locks to deduplicate shared derivations), while `eval` acquires `flock /var/lib/nix-builder/ci-eval.lock` so only one flake evaluation runs on `yifuwuqi` at a time.
- **Execution User**: `nix-builder:nogroup`.
- **Sandboxing Policy**: Default systemd sandboxing (`ProtectSystem`, `ProtectHome`, `PrivateUsers`, `PrivateMounts`) is explicitly relaxed so builds can interact directly with `/nix/store` and utilize Linux mount namespaces. Untrusted auto-maintenance evaluation, builds, and AI repair steps drop privileges via `/run/wrappers/bin/drop-to-none` (util-linux `setpriv` as a setuid/setgid `none:none` wrapper, executable only by group `none`) into an isolated `bubblewrap` mount namespace without access to `/var/lib/nix-builder/.ssh/id_ed25519`, Attic credentials, or `nix-daemon` `trusted-users` capabilities; an nftables output rule (`sandbox-egress`) keeps both that uid and `nixbld` fixed-output derivation workers off loopback, LAN and tailnet addresses, except loopback DNS and uid `none` access to `127.0.0.1:11436` for local `llama-cpp` inference (see [Auto-Maintenance Bot](auto-maintenance.md)).
- **Attic Push Integration**: Injects `ATTIC_INTERNAL_URL = "http://127.0.0.1:24203"` (attic binds loopback behind the local ingress; the runner is on-host) and `ATTIC_CACHE_NAME = "yi"` into the runner environment.

### 4.2 GitHub Actions Runner (`modules/services/github-runner.nix`)

- **Target Repository**: `https://github.com/categoricalcat/nixos`.
- **User**: `nix-builder:nogroup`.
- **Environment Setup**: Runs `setup-ci-env` helper script on initialization to map internal URLs (`FORGEJO_INTERNAL_URL` is the loopback `http://127.0.0.1:24200`, off the gate).
- **Secrets**: Token provisioned via Sops-nix (`tokens/github-runner-nixos`).

______________________________________________________________________

## 5. Gang Deployment & CI/CD Deployment Key (`.forgejo/workflows/cd.yml`)

The automated gang deployment pipeline runs via `deploy-rs` on Forgejo Actions using `ci/deploy.sh`.

### 5.1 Identity & Security Model

- **Runner Identity**: `nix-builder:nogroup` on `yifuwuqi`.
- **Private Key**: SOPS delivers a dedicated ed25519 key to `/var/lib/nix-builder/.ssh/id_ed25519` (`0400 nix-builder:nogroup`).
- **Public Key**: Registered in `secrets/keys.nix` as `keys.ci.deployPublicKey` and authorized in `users.users.root.openssh.authorizedKeys.keys` gang-wide.
- **Least Privilege**: The CI deployment key is **not** an age recipient in `.sops.yaml` / `sopsAgeRecipients`. CI can activate configurations via `deploy-rs`, but cannot decrypt SOPS secrets or read host keys.
- **Operator Lane**: Operator deployment remains root-only (`su -` then `deploy`) via `/persist/keys/ssh/ssh_host_ed25519_key` (resolved automatically via SSH `Match localuser root User root`). CI runner uses its standard `~/.ssh/id_ed25519`.

### 5.2 Rollout & Safety

- **Multi-host Batch Deployments**: The manual dispatch modal uses checkboxes for all target hosts (`yixiaoqing`, `yitaishi`, `yifuwuqi`, `yirukou`) and an `all` toggle, allowing batch deployments of any combination of machines in a single workflow run. When run interactively in a terminal without arguments, `ci/deploy.sh` launches an `fzf -m` multi-select prompt.
- **Per-host Failure Isolation**: `ci/deploy.sh` runs each host in its own errexit subshell. A failing host gets an `::error::` line and is skipped; the remaining hosts still run. The script writes the hosts that passed to `$GITHUB_OUTPUT` as `hosts` and exits non-zero if any host failed. In the single `cd.yml` job, each step (`gate` → `dry-activate` → `diff` → activation) receives only the hosts that passed the step before it, through `if: ${{ !cancelled() && … }}`. A host that fails preflight is never activated, the other hosts are, and the run still ends red. Forgejo drops the outputs of failed jobs, so preflight and activation cannot be split into two jobs.
- **Attic Gate & Eval Reuse**: `ci/deploy.sh` reads host IPs and the shared SSH port directly from `modules/addresses.nix` (pure builtins, zero flake eval) and resolves `{ toplevel, drvPath }` once per run into `$DEPLOY_STATE_FILE`, preferring CI's clean-HEAD eval cache (`/var/lib/nix-builder/ci-eval-cache/<sha>.json`, 24h TTL) and falling back to one batched `nix eval` when absent. Step 1 (`gate`) drops any host whose toplevel closure is not yet verified in Attic (`nix.registry.self` embeds the flake source, so this only passes once CI has built that exact commit).
- **`dry` (Dry-run & Diff)**: Realises the Attic-cached toplevel on the runner (`--option narinfo-cache-negative-ttl 0`) and pushes it to each remote target (`nix copy --substitute-on-destination`; a target-side substitution would trust the negative narinfo yitaishi caches during CI's `--check-cache-status` eval), then runs `$toplevel/bin/switch-to-configuration dry-activate` directly over SSH without invoking `deploy-rs`'s flake evaluation, then prints `dix diff` (or `nix store diff-closures` fallback) for every selected machine.
- **`switch` (Live Activation)**: Performs dry/diff verification, then live activation with `magicRollback` enabled (30s confirm timeout) via `deploy --skip-checks --no-progress .#<host>`, followed by a single-session `nix copy --derivation --substitute-on-destination` so `vulnix` sees nixpkgs patch metadata.
- **`boot` (Bootloader Staging)**: Performs dry/diff verification, then updates the bootloader to boot into the new profile on next reboot without immediate live activation via `ci/deploy.sh boot <host...>` (`deploy --skip-checks --no-progress .#<host> --boot`).
- **Generation Sync**: deploy-rs activation registers the raw toplevel in `/nix/var/nix/profiles/system` — the exact path `switch-to-configuration` writes to `/run/current-system` — so `nh os info` lists a matching generation after remote deploys, same as after local switches. deploy-rs's own rollback machinery (`nix-env --rollback`, re-activation) runs on a separate `/nix/var/nix/profiles/deploy-rs` profile holding `activatable-*` wrapper closures — named to avoid `system-*-link`, which lanzaboote enumerates (non-numeric names break lzbt on Secure Boot hosts). `nix-collect-garbage -d` cleans both profiles.
- **Runner Host Caution & Ordering**: `forgejo-runner-yifuwuqi.service` sets `restartIfChanged = false`, so activating `yifuwuqi` from CI no longer kills the job mid-activation. The deployment script automatically sorts target nodes so that `yifuwuqi` is activated last, after the remote nodes have finished (a failed remote node does not hold it back). Runner changes take effect after `systemctl restart forgejo-runner-yifuwuqi` (as root, while idle) or a reboot.

### 5.3 Key Rotation

To rotate the CI deployment key (as `root` via `su -` in `/home/yi/the.files/nixos`):

```bash
# 1. Mint a new key on any configured host
nix run .#secrets [-- --rotate]

# 2. Update keys.ci.deployPublicKey in secrets/keys.nix

# 3. Ingest private key into SOPS
sops set secrets/secrets.yaml '["keys"]["deploy"]' "$(jq -Rs . < /run/ci-deploy-key/keys/deploy_ed25519)"
shred -u /run/ci-deploy-key/keys/deploy_ed25519
rm -rf /run/ci-deploy-key

# 4. Sync persist secrets and deploy across gang
nix run .#secrets
```

______________________________________________________________________

## 6. Key Source Files

- `.forgejo/workflows/ci.yml`
- `.forgejo/workflows/cd.yml`
- `nix/deploy.nix`
- `nix/ci.nix`
- `ci/build.sh`
- `ci/deploy.sh`
- `ci/lib.sh`
- `modules/services/forgejo-runner.nix`
- `modules/services/github-runner.nix`
- `modules/services/attic/server.nix`
