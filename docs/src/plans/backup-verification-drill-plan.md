# Backup verification drill

Status: Partial. Postgres dumps and a synthetic VM DR test exist; no file-level backup system or backup disk. The `forgejo` and `grafana` dumps await a `yifuwuqi` switch and a first run.

## Objective

Prove backups restore, not just that they were written: deduplicated backups of state (excluding media), weekly integrity checks, and a restore drill that reuses the existing VM test harness and adds live-data restore verification.

## Current state (verified 2026-12-24)

- No restic, borg, or timeshift; no dedicated backup disk and no offsite copy.
- Existing backups (updated 2027-01-01): nightly `postgresqlBackup` for `authelia`, `digarr`, `forgejo` and `grafana` at 01:30, dumps in `/var/backup/postgresql`. The live cluster also holds `vaultwarden`, `rpg` and `rpg_teste`, which no module declares or dumps. Nothing backs up Forgejo repositories/LFS, `/persist` keys, container volumes, or other service state.
- Storage (`yifuwuqi`, single 1 TB NVMe `CT1000P3PSSD8`, no second disk installed): 915 GiB root, **807 GiB used, 63 GiB free (93%)**. `/persist/media` is 481 GiB (exclude); `/home` 71 GiB; `/srv` 16 GiB; `/var` 3.5 GiB; `/persist/keys` 52 KiB. The second M.2 slot is reported empty (not physically re-checked).
- `yifuwuqi`'s `/persist` is a directory on the root disk (holding `media`, `keys`, `monitoring`, `postgresql`); `yirukou` runs tmpfs root + ext4 `/persist` for keys and state.
- **VMs**: no persistent host VMs (containers only), but the repo already has a NixOS VM test suite (`nix/checks/vm/default.nix`), including `dr-recovery` (`secrets/test.nix`): a synthetic clean-VM recovery drill covering `bootstrap-disk`, host-key migration, `sops updatekeys` rekey, Postgres restore, and ingress, run as `nix build .#checks.x86_64-linux.dr-recovery`. The VM harness therefore exists; the drill should extend it instead of adding a hypervisor.
- Secrets are sops-encrypted with PQ age keys under `/persist/keys`; a restore drill must prove fresh decrypt, which `dr-recovery` already rehearses synthetically.

## Decisions

- Use restic for file-level backups (dedup + `restic check`) with the target on an external backup disk in `yifuwuqi`'s empty second M.2 slot or a USB drive. The 63 GiB free on the root disk is not enough for snapshots.
- Backup set: the flake (already in Forgejo), complete PostgreSQL coverage (add Forgejo and Grafana dumps or use one `pg_dumpall`), `yifuwuqi` `/persist` excluding `media` (keys, monitoring, postgres data), `/var/lib` service state (Forgejo repos/LFS, container volumes), `/srv/shares` only if not media, and `yirukou` `/persist`. Exclude `/nix/store` and `/persist/media`.
- Keep weekly `restic check --read-data-subset 1%` and monthly full `restic check`; the restore drill restores a snapshot into a scratch container/tmpfs and verifies sops decrypt and one Postgres restore.
- Extend the VM check (`dr-recovery` or a new check) to exercise the real restore path/format, so restore logic is tested in CI rather than only by hand.
- Offsite copy is a separate follow-up (cloud restic repo or rotated USB); do not leave the only copy on the same host.

## Phases

### 1. Backup target and job

- [ ] (User) Install the second M.2 NVMe (or USB drive) as `yifuwuqi`'s backup target.
- [x] (AI) Extend PostgreSQL dumps to cover `forgejo` and `grafana`.
- [ ] (AI) Add restic backup of the state set on `yifuwuqi` (and `yirukou` `/persist` if reachable), with retention (daily 7, weekly 4, monthly 6) and prune.
- [ ] (AI) Verify the first snapshot completes and `restic snapshots` lists it.

### 2. Integrity monitoring

- [ ] (AI) Weekly `restic check --read-data-subset 1%` timer; alert through existing monitoring on failure.
- [ ] (AI) Monthly full `restic check`.

### 3. Restore drill

- [ ] (AI) Restore a snapshot into scratch storage (Podman container or loop mount), verify sops decrypt using the host key path and restore one Postgres dump.
- [ ] (AI) Integrate the backup restore path into the VM check suite (`dr-recovery` or new check) so it runs in CI.
- [ ] (User) Run the documented restore drill; record date, snapshot id, and pass/fail.

### 4. Offsite copy

- [ ] (User) Choose cloud restic repo (B2/S3) or rotated USB; document the decision.

## Rollout order

1. Backup drive + restic job.
1. Weekly integrity check and alerts.
1. First restore drill; integrate into the VM check; then monthly cadence.
1. Offsite copy.

## Open questions

- Backup target: 2 TB M.2 NVMe or USB drive? (63 GiB free on the root disk today.)
- Offsite option: cloud restic repo (B2/S3) or rotated USB? Cost/privacy tradeoff.
- Does the empty second M.2 slot exist and accept the drive? (docs say yes; physical check needed.)
- Retention acceptable at daily 7 / weekly 4 / monthly 6?
- Should `/persist/keys` (sops, SSH, mTLS keys) be backed up into the same restic repo, or left to the `dr-recovery` rekey path? Backing up keys in an encrypted repo changes key-loss recovery semantics.
