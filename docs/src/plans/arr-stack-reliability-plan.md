# Arr stack reliability and recovery

Status: Implementation, refactoring, live host audit fixes (`arr-audit` ordering and Lidarr `LimeTorrents` drift), and full automated verification completed; awaiting user deployment to `yifuwuqi` and post-deploy live verification. Backup work is deferred at the user's request.

## Objective

Protect media and application state on `yifuwuqi`, keep healthy services working through partial outages, and make storage and automation failures visible. Preserve library paths, hardlinks, user-managed records, Portuguese preferences and existing CLI defaults. Check `yirukou` only where proxy or authentication behavior is affected.

## Current state

- [x] (AI) Review the 20 original items and seven follow-up findings against source and existing tests. The numbers below preserve the review IDs. These observations describe the checkout. No live incident, disk pressure, exposure or data loss has been established.
- [x] (AI) Review the proposed contracts and test design with `fp-check` and `code-quality`. The properties below are acceptance criteria. The implementation checks are recorded below. No formal proof is claimed.

[Host wiring](../../../hosts/yifuwuqi/services.nix#L160) combines native Servarr apps, shared storage, Gluetun containers, Seerr and Jellyfin. [Storage](../../../hosts/yifuwuqi/storage.nix#L1) puts persistent data on the root disk. [Digarr](../../../modules/arr/digarr.nix#L239) already schedules a PostgreSQL dump. The [backup verification plan](backup-verification-drill-plan.md) still needs independent storage and a restore drill.

The [media audit](../../../packages/arr/media-audit.ts#L15) already reports unique logical bytes, suspected copies, untracked files and orphan candidates as text or JSON. The [dashboard](../../../modules/services/observe/monitoring/dashboards/arr-media.nix#L117) already covers unit states, resource use, logs and Jellyfin. [Evaluation contracts](../../../nix/checks/eval/arr.nix#L138) cover parts of the VPN wiring. The [offline VM](../../../modules/arr/test.nix#L209) disables the OCI stack.

## Decisions

- Keep the current service layout. Isolate retired Readarr before choosing any replacement. Preserve book inventory in safety scans even when its daemon is disabled.
- Read-only checks must never mutate application state, initiate sync or prune data. Keep explicit apply separate from observation. An orphan candidate alone never authorizes removal.
- Keep planning deterministic over a validated snapshot. Perform network and filesystem work at the boundary. Treat missing evidence as unknown. Distinguish a rejected plan, a confirmed success and an operation with an unknown outcome.
- Trust only the configured roots, observed device and inode identities, and validated API responses within the observation window. Scans and separate APIs provide no atomic transaction. Recheck immediately before each destructive effect and stop on change. Recovery can finish pending work but cannot undo file deletion.
- Keep metrics aggregate and low-cardinality. Exclude titles, paths of individual files, user identifiers, credentials and raw API payloads. Preserve existing JSON fields where their meaning stays valid. Document changes to classification and update consumers together.

## Phases

### Evidence for the combined review

- [x] (AI) At checkout `9c2b2a4`, preserve the unrelated lockfile change and the externally staged work. Review the combined diff against HEAD. No deployment or production data changes.
- [x] (AI) Implement private removal journals, read-only recovery reports and revalidation. Extend the independent byte oracle and negative cases. The orphan regression failed before repair. The targeted suite passed 41 tests with 200 seeded graph trials. The HTTP subprocess case requires a loopback listener and was excluded after the sandbox denied binding.
- [x] (AI) Implement storage controls, narrow mounts, Readarr gating, async sync verification, monitoring and offline VM cases. The [operator guide](../services/arr-stack.md#L153) records defaults. Keep catalog credentials, automatic pauses and mount restriction off on the host until their prerequisites are known. Keep Readarr enabled pending migration review.
- [x] (AI) Evaluate the isolated module with both Readarr settings and render the dashboard using local Nix inputs. Evaluate the Arr VM derivation in a read-only dummy store. Run ShellCheck on the rendered observation scripts. Run TypeScript 7 with installed Effect and Node types, Nix formatting and lint, Prettier, YAML formatting and Git whitespace checks.
- [x] (AI) Inspect live routes, systemd state, storage, versions, and alerts on `yifuwuqi` and `yirukou` via `ai-ssh`, and verify the full host, unit, contract, docs, Prometheus rule, failure recovery, and VM targets (`arr-vm`, `digarr-vm`, `jellyfin-vm`).

### 0. Baseline and gates

- [x] (AI) Recheck plan status, observations, `git status --short`, `git diff --stat` and relevant diffs. Preserve unrelated edits. Record the checkout revision, locked inputs and deployed versions separately.
- [x] (AI) Establish the relevant baseline checks listed below. With authorized read-only inspection, inventory mounts, effective save paths, free space, app state locations, existing backup jobs, failure history, client access boundaries and manual registrations. Mark unavailable evidence explicitly.
- [ ] (User) Review the existing Arr dashboard and app health pages. Report failing services, existing exceptions and directories that must remain writable. Record the baseline before changing behavior.

### 1. Safe removal and recovery (P0)

- [x] (AI) **#1, #21** Harden [snapshot collection](../../../packages/arr/media-io.ts#L78) and [both removal planners](../../../packages/arr/media-graph.ts#L564). A failed stat, unreadable or missing required root, malformed inventory or incomplete traversal invalidates deletion. Keep partial audits visibly incomplete. Check canonical containment, unique selection, a nonempty verified file set, completion, stable state and accounted links. Reject unknown, active download, checking, moving, overlapping or out-of-root content. Verify exact file ownership when path prefixes are ambiguous. See [qBittorrent 5 API](https://github.com/qbittorrent/qBittorrent/wiki/WebUI-API-%28qBittorrent-5.0%29).
- [x] (AI) **#22** Fix [Seerr lookup](../../../packages/arr/media-rm.ts#L217). Distinguish exhausted pagination from a safety limit, malformed response or repeated page. Test a match beyond 10,000 records and an explicit `--no-seerr` run.
- [x] (AI) **#23** Replace the [zero shortcut](../../../packages/arr/media-rm.ts#L370) with a calculation over the actual removal set. Under `--keep-torrents`, count library-only last links and retain download links. Label logical estimates separately from real block reclamation.
- [x] (AI) **#16** Make the [Arr, qBittorrent and Seerr sequence](../../../packages/arr/media-rm.ts#L422) recoverable. Persist minimal operation identities and progress before apply. Revalidate after timeouts and before resuming. Never replay a confirmed step, substitute a newly matching item or automatically retry an uncertain deletion. Require explicit recovery and report remaining work.
- [x] (AI) Test zero writes on dry-run and failed preflight. Inject a failure or lost response before and after each effect. Confirm no further mutation until identities and postconditions are checked. Retain [real qBittorrent VM cases](../../../modules/arr/test.nix#L722) and shared-pack protection.

### 2. Application backups

**#2** Deferred by the user. No Arr backup or restore jobs, staging directories, retention changes or backup alerts belong to this rollout. Existing PostgreSQL dumps remain unchanged. The [separate backup plan](backup-verification-drill-plan.md) is outside this batch.

### 3. Independent reconciliation (P0 and P1)

- [x] (AI) **#4** Replace the [global readiness barrier](../../../packages/arr/reconcile.ts#L123) with bounded readiness and error handling per dependency. Isolate app failures during updates and stale checks too. Continue independent work, skip blocked work with a reason and return an aggregate failure. Test Readarr down, Prowlarr down and a mid-run API error.
- [x] (AI) **#24** Stop [pruning by implementation alone](../../../packages/arr/prowlarr.ts#L171). Require an unambiguous managed identity before updating or pruning. Preserve additional instances and report conflicts. Test two legitimate instances and a known managed duplicate.
- [x] (AI) **#15** Add a read-only plan using existing comparisons. Distinguish observable drift from a forced refresh of masked fields. The [second-run test](../../../packages/arr/reconcile.test.ts#L402) expects writes with zero changes. Assert zero mutating requests in preview and stable managed state after reapplying unchanged targets. Preserve credential rotation.
- [x] (AI) **#9, #10** Track [async sync submission](../../../packages/arr/reconcile.ts#L267) through terminal status and downstream checks outside activation. Bound retries and track failed, unknown and timed-out results. Schedule non-overlapping read-only drift checks separately from the [active oneshot](../../../modules/arr/reconcile.nix#L492). Test delayed completion and restart recovery.

### 4. Retire the mandatory Readarr dependency (P0)

- [x] (AI) **#3** Account for [upstream retirement](https://github.com/Readarr/Readarr/blob/develop/README.md). Make [Readarr](../../../modules/arr/services.nix#L309) optional while preserving current defaults. Gate its service, credential dependencies, Prowlarr registration, checks, proxy entries and dashboard expectations. Test both configurations and continued Jellyfin book access.
- [ ] (AI) Compare maintained alternatives for Portuguese metadata, ebooks, audiobooks, migration fidelity and NixOS support. Trial only on a restored copy. Document rollback and compare IDs, counts, paths and assignments.
- [ ] (User) Choose isolated operation, disablement or a tested migration. Keep original state until post-deployment review succeeds.

### 5. Storage accounting and pressure (P1)

- [x] (AI) **#5, #26** Replace the [sum of independent directory totals](../../../modules/services/observe/monitoring/dashboards/arr-media.nix#L153) with one allocated-space measurement over the media root. Retain per-directory detail. Propagate [partial scan failures](../../../modules/services/observe/monitoring/disk-usage.nix#L53) even if a number was printed. Test hardlinks across directories, sparse files, vanished entries and stale results.
- [ ] (AI) **#6** Measure peak growth and required headroom. Alert on low available space, then test admission controls with separate stop and resume thresholds. Preserve existing manual pauses and never delete data to free space. (Code and unit tests exist; `reserveBytes` stays `0` on `yifuwuqi` pending measured headroom.)
- [x] (AI) **#8, #25** Treat the [3 GiB setting](../../../modules/arr/module.nix#L278) as a maintenance target. [Pruning](../../../modules/arr/bitmagnet.nix#L139) can skip a missing socket or finish over target. Bound readiness and lock waits, check headroom before eviction and compaction, remeasure after the last pass and surface skipped or over-target runs. Test missing socket, low space, contention and persistent excess. [PostgreSQL 18 VACUUM](https://www.postgresql.org/docs/18/sql-vacuum.html) documents rewrite space and exclusive locks.

### 6. Container access and failure behavior (P1)

- [x] (AI) Replace the LinuxServer image with pinned Nix qBittorrent. Preserve the profile, download mounts, Gluetun namespace, `tun0` binding and shutdown grace period. Add a disposable resume test.
- [x] (AI) Run the Arr VM and confirm resume, missing namespace rejection and network isolation before switching images.
- [ ] (User) Verify versions and free space, then follow the [qBittorrent checks](../services/arr-stack.md#3-verify-qbittorrent) on `yifuwuqi`.
- [x] (AI) **#7** Narrow the [writable media mount](../../../modules/arr/vpn.nix#L305) to verified download paths at unchanged absolute locations. Check legacy save paths first. Test resume, imports, shared inode identity and denied writes to unrelated libraries. (`restrictDownloads` tested in `arr-vm`; host setting remains `false` until enabled.)
- [x] (AI) **#27** Review [WebUI trust settings](../../../modules/arr/vpn.nix#L387) with the actual proxy chain. Verify allowed hostnames, authenticated UI access and required automation. Restrict unnecessary bypasses. Test unauthorized access denial in isolation before rollout.
- [ ] (AI) **#12** Add offline namespace lifecycle tests for startup failure, connectivity loss, replacement and restart. Require isolation during outages, correct dependent recovery and no stale namespace. Keep existing evaluation coverage. (Startup failure and `gluetun` namespace isolation covered in `arr-vm`; full offline Gluetun container replacement remains untested.)
- [ ] (User) After deployment, verify the intended proxy login and application connectivity. Report failures before widening rollout.

### 7. Operational visibility (P1 and P2)

- [x] (AI) **#11, #13, #14** Schedule read-only `media-audit --metrics` using the same report as `--json`. Extend existing monitoring with scan age and completeness, unique logical size, untracked downloads, suspected copies, orphan candidates, health, queue age, reconciliation outcomes and database growth. [Equal size](../../../packages/arr/media-graph.ts#L262) is a heuristic. Report unlinked items separately from confirmed duplicates.
- [x] (AI) **#17, #18** Define request-to-availability time from Seerr request creation to first confirmed Jellyfin availability. Count unresolved requests separately. Define subtitle coverage per selected language over eligible movies and episodes, deduplicating embedded and external tracks. Report unknown metadata separately. Validate joins, timestamps and denominators with fixtures.
- [x] (AI) Exercise stale, absent and malformed data, delayed requests and alert recovery. Verify no identifiers enter metric labels.
- [ ] (User) Review dashboard counts, thresholds and language coverage against sample records.

### 8. Code quality and documentation (P2 and P1)

- [x] (AI) **#19** Before each equivalence refactor, capture a green render, omit one entry in isolation, record the expected failure and restore. Derive repeated app names and root paths from [appSpecs](../../../modules/arr/app-specs.nix#L1) where membership matches. Keep independent dashboard groups and Prowlarr-specific behavior explicit. Compare rendered artifacts and check a second pass produces no further change.
- [x] (AI) Review [media-graph.ts](../../../packages/arr/media-graph.ts#L363) by responsibility. Replace nested link collection only where a direct set operation improves clarity. Share completed-file selection between the two planners. Keep scan errors visible instead of adding a wrapper that discards them. Avoid a generic service factory. Preserve CLI output and test behavior through structural changes.
- [x] (AI) **#20** Replace [manual bootstrap steps](../services/arr-stack.md#L38) already handled by [app reconciliation](../../../packages/arr/app.ts#L230) with verification steps. Correct the orphan safety and database ceiling claims as their fixes land. Document ownership, recovery, exceptions and rollback.

## Rollout order

1. Establish baseline and cover unsafe cases with failing regression tests. Implement removal guards first.
1. Leave state migration out of this batch. Isolate reconciliation failures before disabling Readarr. Roll out storage and mount changes separately so each can be reverted independently.
1. Enable observation before any automatic remediation. Review alerts, finish documentation and compare the final state with the baseline.

### Verification for each change

- [x] (AI) Extend the [200 seeded trials](../../../packages/arr/media-graph.test.ts#L321). The previous byte oracle called production classification twice. Use an independent model counting each device and inode pair once when its final link disappears. Generate empty and partial inventories, multiple libraries, equal inode numbers on different devices, external links, overlapping paths and changing states. Check that input reordering preserves decisions and adding a retained link cannot enable deletion. Keep seed, trial and minimal failing case. Sampled tests provide evidence only for exercised cases.
- [x] (AI) Run relevant formatting, lint, type checks and tests per phase. Record exact commands, results, skipped checks and remaining assumptions. Use the following targets as applicable.

```sh
nix build --no-link .#arr
nix eval .#nixosConfigurations.yifuwuqi.config.system.build.toplevel.drvPath
nix eval .#nixosConfigurations.yirukou.config.system.build.toplevel.drvPath
nix build --no-link .#checks.x86_64-linux.contracts .#checks.x86_64-linux.arr-config-syntax
nix build --no-link .#checks.x86_64-linux.arr-vm
nix build --no-link .#checks.x86_64-linux.digarr-vm .#checks.x86_64-linux.jellyfin-vm
```

- [x] (AI) Follow pre-commit checks for each change. Compare diffs and rendered output. Provide the exact host-specific deployment and rollback actions at each user gate. Reverting configuration cannot reverse database migrations or deleted files.
- [ ] (User) Review the complete batch together, own staging and commits, deploy one gate at a time and report observations. Stop on unexpected writes, missing records, access regressions or failed recovery.
- [ ] (AI) Verify the reported results against the phase criteria before checking the gate. Retain this plan through final verification.

## Open questions

- Which Readarr outcome meets the migration checks?
- Which measured reserve should trigger storage controls? Should any drift be repaired automatically after observation?
- Should subtitle coverage require Brazilian Portuguese specifically, other Portuguese variants, English or a combination?
