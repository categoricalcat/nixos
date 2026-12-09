# yixiaoqing LUKS2 Deferral

## Status: DEFERRED — not started; the host stays fleet-live and unmodified. This plan is the single owner of `yixiaoqing`'s deferred work: every other plan dropped the host from consideration on 2026-12-08 and parked its LUKS2 reprovision here. It starts only when a convenient window exists; nothing else gates on it.

## Objective

Give `yixiaoqing` (the mobile laptop, the fleet's highest physical-theft exposure) full-disk LUKS2 encryption using the already-deployed declarative template — and keep the rest of the plan corpus free of `yixiaoqing`-scoped work: any future `yixiaoqing` task lands in this file, not in the other plans.

## Current state

- **Host**: alive, deployed, and unchanged in the fleet — registry entry, deploy node, PQ ML-DSA-44 host key, SOPS `age1pq1` identity, and mesh membership all stay. Nothing in this plan touches the running system until its window runs.
- **Disk today** (`hosts/yixiaoqing/hardware.nix`): plain ext4 root (`8e1677d4-bc8f-4aa0-ba94-4a52aeead21e`), VFAT ESP, and an unencrypted swap partition — zero encryption at rest.
- **Template is ready** (landed with the PQ plan's Stage 6b AI half on 2026-12-06): `secrets/scripts/bootstrap-disk.sh --encrypt` mints LUKS2 (`aes-xts-plain64`, key-size 512, Argon2id, `m=1 GiB`, `p=4`) with encrypted swap (hibernation ruled out), and [bootstrap-runbook §2.1.1](../hardware/bootstrap-runbook.md) documents `systemd-cryptenroll --tpm2-device=auto --tpm2-with-pin=yes` / `--fido2-device=auto`.
- **PQ context**: LUKS2's at-rest strength is symmetric (AES-256-XTS keeps a ≥128-bit margin under Grover), so the quantum-relevant surfaces are the ones that must *survive* the reprovision: the PQ SSH host key and the SOPS identity under `/persist/keys`.

## Decisions

1. **Defer, don't gate**: no plan or lane waits on this one; it starts when the user schedules it.
1. **Reprovision, not in-place**: the bootstrap-disk template repartitions; data is backed up first per the runbook.
1. **Unlock factors**: passphrase (min 8 chars, prompted once and piped) + TPM2 with PIN + the FIDO2 token already registered fleet-wide (`secrets/keys/yi-fido/`).
1. **Post-reprovision key hygiene**: preserve existing host and user identities across the wipe rather than rotating fleet keys — back up `/persist/keys` (`ssh/`, `sops/`, `passwords/root`), `/var/lib/ai-ssh`, and `~yi/.ssh` before sanitizing the NVMe, restore them onto the LUKS2 root, run `nix run .#secrets` to converge derived state, and assert `git diff --exit-code secrets/keys/yixiaoqing/` (zero fleet rekey or `known_hosts` churn).

## Phases

### Phase 1 — Window and backup

- [ ] `(User)` Schedule the maintenance window and back up user data plus existing identities (`/persist/keys/{ssh,sops,passwords/root}`, `/var/lib/ai-ssh`, `~yi/.ssh`) per the [bootstrap runbook](../hardware/bootstrap-runbook.md).

### Phase 2 — Reprovision

- [ ] `(User)` Sanitize the NVMe (`blkdiscard` / NVMe sanitize so pre-LUKS plaintext key blocks are cleared) and run `bootstrap-disk.sh --encrypt` per runbook §2.1.1.
- [ ] `(AI)` Update `hosts/yixiaoqing/hardware.nix` for the encrypted layout: `boot.initrd.luks.devices.{root,swap}` with `crypttabExtraOpts = [ "tpm2-device=auto" "fido2-device=auto" ]`, `fileSystems."/".device = "/dev/mapper/root"`, `swapDevices = [ { device = "/dev/mapper/swap"; } ]`, and the new ESP and LUKS UUIDs.
- [ ] `(User)` Restore `/persist/keys`, `/var/lib/ai-ssh`, and `~yi/.ssh` onto the mounted LUKS2 root, install NixOS, run `nix run .#secrets` to converge derived state (verifying `git diff --exit-code secrets/keys/yixiaoqing/`), and enroll TPM2-PIN and FIDO2 unlock per runbook §2.1.1.

### Phase 3 — Verify and retire

- [ ] `(User)` Confirm all three unlock paths (TPM2-PIN, FIDO2, passphrase), encrypted swap, and a clean boot.
- [ ] `(AI)` Re-verify the fleet gates against the reprovisioned host: `ai-ssh yixiaoqing hostname`, SOPS decryption via `/persist/keys/sops/age-pq.key`, the PQ known-hosts pin, and the deploy lane from `yifuwuqi`.
- [ ] `(AI)` Update `docs/src/hosts/yixiaoqing.md` with the encrypted layout and retire this plan in the same change set.

## Rollout order

A standalone, user-paced release: the reprovision generation carries no other lane's changes.

- The LUKS2 template applies to `yitaishi` and the servers on their *next planned* disk reprovision — opportunistic and explicitly outside this plan's scope.

## Open questions

- Should the FIDO2 unlock factor reuse the single `yi@yixiaoqing` token already registered for SSH, or enroll a second token dedicated to unlock? (The 2026-12-06 single-token decision suggests one is enough.)
