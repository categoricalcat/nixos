# Hydra CI and signed binary cache migration

Status: Proposed, 2026-12-16. Source review only. No migration, compatibility test or live cutover has run.

## Objective

Make Hydra the only scheduler for committed Nix CI builds. Retire the custom Forgejo build matrix and, once signed substitution and retention work independently, Attic. Keep Forgejo for Git, audits, maintenance and manual deployment. A successful build must be deployable without compiling it again.

## Current state

- [The flake](../../../nix/ci.nix) already exposes `hydraJobs`: all `x86_64-linux` checks (including packages and VM tests), five `nixos-<host>` systems and three `shell-<name>` environments. [Deployment](../../../nix/deploy.nix) covers four hosts; `yichuang` builds but does not deploy.
- [Forgejo CI](../../../.forgejo/workflows/ci.yml) runs on pushes to `main` and `develop` and manual dispatch. Despite the [pipeline guide](../services/ci-cd.md), there is no pull-request trigger. `ci/build.sh` splits evaluation between `yifuwuqi` and `yitaishi`, dispatches by attribute, publishes to Attic and pins outputs. Its `built` verdict counts successful requests, not compilations. [Lix output locks](https://git.lix.systems/lix-project/lix/src/tag/2.96.0/lix/libstore/build/derivation-goal.cc) allow reuse within one store; overlapping jobs do not establish duplicate compilation across machines.
- [CD](../../../ci/deploy.sh) reuses a 24-hour evaluation cache or evaluates the checkout, then checks the host's Attic `.narinfo`. That checks neither CI success nor the entire closure. `deploy-rs` also requests a separate activation wrapper. The [maintenance bot](../../../ci/auto-maintenance.sh) verifies an uncommitted archive in a sandbox, not a Git revision Hydra can fetch.
- [All five hosts](../../../modules/nix-settings.nix) trust Attic. Its GC window is three days; the keeper re-pushes active closures from CI roots every six hours. [November measurements](../hardware/new-compute-host-research.md) recorded `nix-eval-jobs` peaking at 13.6 GiB RSS + swap on `yifuwuqi`. Re-measure before removing split evaluation.

### Maintenance budget

Baseline `5b23be1`: 2,037 physical lines including comments and blanks. Count `ci/*.sh`, `.forgejo/workflows/*.yml`, `nix/{ci,deploy}.nix`, `modules/{distributed-builds,services/forgejo-runner}.nix`, `modules/services/attic/*.nix` and both `wipe-attic-cache` files (16 files).

- Remove `ci/build.sh` (513), the three Attic modules (217) and the wipe script and package (52): **782 gross lines**, including 551 Bash lines.
- Earlier estimate: 1,449–1,699 production lines after migration, plus 250–400 new test lines. These are estimates, not measured savings.
- Target at least 20% less maintained production code: **1,629 lines or fewer**. Charge every new module, adapter and net change in shared files to the baseline. Report tests and documentation separately. Review a miss before cutover; never drop checks to meet the budget.

## Decisions

1. **One job definition.** Keep `hydraJobs` as the source of truth. Derive builder capabilities and weights from the [host registry](../../../modules/addresses/hosts.nix) and [build configuration](../../../modules/distributed-builds.nix). Keep ordinary distributed Nix builds for developers. Do not port shell partitioning, retries, per-job state or GC bookkeeping into another orchestrator.
1. **One coordinator, two builders.** `yifuwuqi` runs the evaluator, queue, UI, existing PostgreSQL instance and a local builder. Prefer `yitaishi` when online. The [locked nixpkgs](../../../flake.lock) revision `0e38b80e8995` uses `services.hydra-builder` over gRPC, not `buildMachinesFiles` (`nixos/modules/services/continuous-integration/hydra/{default,builder}.nix`). Start with one concurrent jobset; measure memory per evaluation separately.
1. **Separate build identity from availability.** For a clean repository revision, compare `job name → (drvPath, named output paths)` with the flake. Keep evaluation errors explicit. A reused build counts only through membership in that revision's evaluation. A green branch tip, matching job name or cache hit alone never authorizes deployment.
1. **One signed cache for clients.** Prefer the [coordinator store](https://nixos.github.io/hydra/architecture.html#destination-store) with Hydra-managed roots. [Cache publication](https://nixos.github.io/hydra/configuration.html#populating-a-cache) does not establish that the pinned server supplies signed HTTP substitutes. Test native serving first; otherwise test `services.harmonia.cache` over an isolated CI store. Never sign the shared host's arbitrary store paths. Keep Attic if neither passes.
1. **Separate trust.** Keep the Hydra UI and live logs behind [Authelia on `yirukou`](../services/dns-and-proxy.md). Give Nix clients a separate read-only, network-restricted cache endpoint. Keep queue administration local and authenticate builder traffic over the mesh. No deploy credentials in Hydra, signing material in builds, or trusted Hydra ad-hoc socket in the bot sandbox.

## Phases

### 1. Establish the comparison before implementation

- [ ] `(AI)` Capture a green, clean SHA, locked inputs, complete job map, rendered registry and four deployment profile paths. Compare two evaluations of the **same** SHA: [the registry](../../../modules/nix-settings.nix) embeds `self`, so source metadata matters. Omit one job in a fixture, require a named mismatch, restore and rerun green.
- [ ] `(AI)` Record cold and warm evaluation time, peak memory, queue wait, executed derivations by builder, cache transfers and retained bytes with `yitaishi` online and offline. Distinguish `package-arr`, `arr-vm` and `nixos-yifuwuqi` requests from actual executions of their shared dependency. Record missing measurements as unknown.
- [ ] `(User)` Confirm external Attic readers and writers, required Forgejo status names, supported manual refs and the rollback window before changing their contracts.

### 2. Test compatibility in disposable VMs

- [ ] `(AI)` Add a `hydra-ci` check via [integration checks](../../../nix/checks/integration.nix), starting from the pinned `nixos/tests/hydra` fixture. Exercise the fleet's Lix 2.96, a locked flake, PostgreSQL socket initialization and restart, a local build and a remote build. Give database creation to one owner: do not provision Hydra's local database again via `pgDatabases`.
- [ ] `(AI)` Exercise trusted upstream substitution, KVM job routing, builder disconnection and recovery. Require local progress without `yitaishi`, no recursive offloading, and no second execution of a completed shared output on replay. Test a failed dependency and an independent successful job. Count executions, not Hydra rows.
- [ ] `(AI)` Check the pinned [Hydra API](https://nixos.github.io/hydra/api.html) for flake revision, evaluation membership, output paths and terminal status, including reused builds. Test signed [Gitea webhooks](https://nixos.github.io/hydra/webhooks.html#gitea) and status reporting against Forgejo. Do not assume a Git-input plugin supports flake jobsets. Stop if exact revision attribution is unavailable.

### 3. Replace orchestration and qualify the cache

- [ ] `(AI)` Configure `develop` and `main` jobsets, manual requests, resource limits, backup/restore, alerts and ingress. Reuse the registry for ports and routes. Update the [fleet contracts](../../../nix/checks/contracts/default.nix) for unit inventory, listeners, trust and deployment coverage. Verify rendered units and nginx config; no new WAN listener.
- [ ] `(AI)` Add `deploy-<host>` jobs from the existing `deploy.nodes` profile paths for the four wrappers only. Reject naming collisions. Compare Hydra and a clean checkout at each tested SHA; require all original jobs plus the declared additions. Missing or failed jobs prevent a green CI status. Test duplicate events, reordered deliveries and two quick pushes. Keep any Forgejo adapter limited to triggering and reporting.
- [ ] `(AI)` In a fresh client store with builds disabled and only the proposed cache enabled, fetch full signed system, wrapper, package and shell closures before and after GC. Check retained rollback revisions, `.drv` availability for CD and reclamation of expired fixtures. Reject wrong signatures, missing references and unrelated local or bot-only paths. Measure disk growth with Hydra's `keep-outputs` and `keep-derivations`.

### 4. Preserve deployment and maintenance behavior

- [ ] `(AI)` Replace the SHA-file and `in_attic` lookup with one per-run result keyed by repository, revision and host. Separate fetching from the decision. Require successful matching system and wrapper jobs, path parity and usable signed closures. Missing, stale, ambiguous, malformed or unavailable results block that host before activation. Never fall back to compiling in CD.
- [ ] `(AI)` Replay fixed API fixtures in different orders and with duplicates; the selected paths or rejection must not change. Test a wrong SHA with identical outputs, a partial cache and mixed host success. In VMs exercise [manual CD](../../../.forgejo/workflows/cd.yml), dry activation, closure diff, switch/boot, rollback, `.drv` transfer, per-host isolation and `yifuwuqi` last. Require zero new builds during deployment.
- [ ] `(AI)` Keep `flake-checker` and Trivy in Forgejo. Preserve Git-free sandbox verification, repair and protected-path checks for unpublished bot changes. Delegate committed builds to Hydra; remove `nix-fast-build` only if an isolated replacement covers pre-publication failures without granting new trust.

### 5. Retire the old path after live acceptance

- [ ] `(AI)` Remove the disabled matrix, `ci/build.sh`, `ci-build` packaging, CI SSH evaluation and temporary result cache. Drop obsolete helpers from `ci/lib.sh`; keep deployment logic out of the scheduler. Preserve operator deploy and non-CI build paths.
- [ ] `(AI)` Remove Attic server, client, trust, publishing, keeper, GC timer and wipe tooling. Update registry, monitoring, recovery fixtures, bootstrap and service guides. Recount production and test LOC and repeat the release checks below.

## Rollout order

Complete phases 1–4 in isolation. Keep new triggers and the CD gate inactive until handoff. At each user gate, provide one exact action and wait for confirmation. Record the result here before advancing.

- [ ] `(AI)` Review projected LOC and resource use. Require `nix fmt -- --fail-on-change`, `nix flake check --no-build` and `nix build --no-link .#checks.x86_64-linux.{contracts,nix-unit-tests,hydra-ci,nginx-confinement,dr-recovery,arr-vm,docs,docs-links,docs-registry-sync}`. Record evaluation, fixture, VM and live evidence separately.
- [ ] `(User)` Confirm a recoverable backup and known-good runner generation.
- [ ] `(User)` Provision runtime credentials before deploying the coordinator.
- [ ] `(User)` Deploy `yifuwuqi` with the local builder first. Keep existing CI authoritative.
- [ ] `(AI)` Verify local evaluation, build, restore readiness and memory headroom on a fixed revision.
- [ ] `(User)` Add `yitaishi` as a builder.
- [ ] `(AI)` Verify remote execution and local fallback. Compare against the recorded run, not two permanently active pipelines.
- [ ] `(User)` Enable the new ingress on `yirukou` alongside Attic.
- [ ] `(User)` Add the new cache trust on `yixiaoqing` as the canary.
- [ ] `(AI)` Verify signed substitution without Attic, browser authentication, logs and exact-SHA status on the canary run.
- [ ] `(User)` Roll out cache trust one host at a time, including `yichuang` separately from deploy-rs. Retain old trust for rollback.
- [ ] `(User)` Pause deployment and drain the Forgejo build queue.
- [ ] `(User)` Switch build triggers and required statuses to Hydra. Disable the old matrix.
- [ ] `(AI)` Confirm a real push has the expected audit and build statuses, with one active scheduler.
- [ ] `(User)` Enable the Hydra CD gate.
- [ ] `(User)` Run manual CD in `dry` mode for the accepted SHA.
- [ ] `(AI)` Verify paths, zero compilation, all five clients and a live GC cycle.
- [ ] `(User)` Approve phase 5 after the rollback window.
- [ ] `(User)` Deploy the checked cleanup one host at a time. Restart the Forgejo runner only when idle (`restartIfChanged = false`).
- [ ] `(AI)` Verify the next push, cache fetch and user-triggered dry run. Move evidence to permanent docs and retire this plan.

**Rollback:** At any failed gate, stop. Before handoff, leave Forgejo and Attic authoritative. After handoff, the user pauses CD and Hydra triggers, restores the known-good workflow, status policy, runner and cache trust, then verifies the legacy build and dry run before resuming deployment. Deleting old credentials or stored data requires separate explicit approval.

## Open questions

- Does the pinned Hydra support signed, CI-scoped serving directly? If not, can an isolated Harmonia store meet the storage and maintenance budget?
- Can Forgejo's required statuses and manual dispatch map to immutable flake revisions without custom scheduling?
- Which external Attic clients need a transition, and how many successful revisions must remain available for rollback?
