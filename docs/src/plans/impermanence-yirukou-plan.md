# Impermanence on yirukou (Edge Router & Gateway)

## Status: BURNING IN — Deploy 2 live and verified across two reboots 2026-12-09 on `yirukou` (`system-243-link`: `/` tmpfs `2G` / 1.5M used, `/persist` ext4 `199G` free, canary `PASSED`, zero failed units, single-ID continuous journald, all 10 core daemons + all 11 Prometheus scrape jobs up, DNSSEC/DoH/Tailscale green); awaiting the next daily `security-audit-cve` scan (`--sweep-root /persist`, next slot 17:40 -03) and the ~7-day `nix-gc` burn-in window before Deploy 3 (cleanup & retirement).

## Objective

Deploy **impermanence** (root-on-tmpfs with selective persistent storage under `/persist`) to **`yirukou`** using a zero-repartitioning, in-place Ext4 strategy with full rollback safety, driven through three declarative NixOS deploys instead of ad-hoc pre/post SSH scripts.

`yirukou` keeps its **full monitoring stack** (security monitor, node/systemd/smartctl/nginx/adguard/unbound/valkey/smokeping/blackbox/process exporters, vector) and its **CVE scan**. Only the storage layout changes.

### Scope

Owns:

- `yirukou`'s mount layout, persistence list, declarative pre-cutover staging (`storage/prep.{nix,sh}`), boot-staged cutover, rollback, and post-window cleanup.
- The two shared-code changes impermanence forces: `services.security-monitor.unownedSweepRoot`, and the initrd ordering + journald continuity proof in a VM test.

Not owned here:

- Network policy and service configuration on `yirukou` (retired plans; live rules in [yirukou](../hosts/yirukou.md)).
- Certificates: live architecture in [dns-and-proxy.md](../services/dns-and-proxy.md), PKI runbook in [secrets.md](../services/secrets.md); the DNS resolver hop (`yifuwuqi` resolving over DoT to `yirukou`'s AdGuard) is deployed and documented there.

Persists state the other plans rely on: `/var/lib/tailscale` (VPN to LAN subnet router), `/var/cache/vulnix` and `/var/lib/prometheus-node-exporter` (security-monitor gates), and `/persist/keys` (sops, sshd, mTLS, AdGuard private rewrites).

______________________________________________________________________

## Evidence Status

- **Repository-verified 2026-11-22**: `nixos-rebuild` is absent from `yirukou`'s closure (`system.disableInstallerTools = true`); `nginx` denies loopback via `restrictedProxyConfig`; sops runs as `sops-install-secrets.service`.
- **Input-verified 2026-11-22 / 2026-12-09** against `/etc/nix/inputs` and locked `impermanence`: bind mounts in `fileSystems` are prefixed with `/sysroot` in the initrd and gain `x-systemd.requires-mounts-for=/sysroot/<depends>`; `utils.pathsNeededForBoot` includes `/var/log` and `/var/lib/nixos`; `systemd-tmpfiles-resetup` runs `systemd-tmpfiles --create --remove --exclude-prefix=/dev` on `switch` (`f` creates missing files without truncating existing ones; `R` recursively deletes paths without following symlinks); `initrd-nixos-activation` runs `chroot /sysroot "$closure/prepare-root"` (`initrd.nix:795`) → `$systemConfig/activate` (`stage-2-init.sh:137`) → `persist-files` (`impermanence/nixos.nix:477`) **before `initrd-switch-root`**, so `/etc/machine-id` is already bind-mounted before stage-2 PID 1 and `systemd-journald` start (`systemd-machine-id-commit` suppressed in `nixos.nix:505-508`); `yirukou` evaluates `boot.lanzaboote.enable = false`, `boot.loader.systemd-boot.editor = true`, `boot.initrd.systemd.emergencyAccess = false`, `systemd.enableEmergencyMode = true`; `findmnt` accepts one target per invocation; `nix flake lock --update-input` is deprecated under Lix 2.96.
- **Repository + VM verified 2026-12-08 / 2026-12-09**: the rendered initrd-fstab carries all five entries (`/` tmpfs, `/persist`, and the three binds) with `x-initrd.mount` and `x-systemd.requires-mounts-for=/sysroot/persist`; the `yirukou-storage` VM test (`pkgs.testers.runNixOSTest`) boots the layout with `services.journald.settings.Journal.Storage = "persistent"` and asserts mounts (`size=2G`, `mode=755`), canary survival across every persistence lane, `0700` modes (`yi:yi` on `/var/lib/ai-ssh`), `ext4` bind mounts on `/etc/machine-id` and `/var/lib/logrotate.status`, single-directory `/var/log/journal/<machine-id>` with continuous `journalctl --list-boots` across two reboots, and zero failed units. Two test findings shape Deploy 1 and verification: `findmnt` reports a bind's backing fsroot *inside* the ext4 (`[<name>]`, not `[/persist/<name>]`), and impermanence's `mount-file.bash` never creates a missing source (so Deploy 1 pre-creates absent optional persisted files via `tmpfiles` `f` rules).
- **Live-host verified 2026-12-09** via `ai-ssh yirukou` and Prometheus on `yifuwuqi` (`127.0.0.1:24090`): `/` is `ext4 /dev/nvme0n1p2`, `/nix/store` is a read-only bind from `/dev/nvme0n1p2`, `/boot` is `vfat /dev/nvme0n1p1`; `kea-dhcp4-server`, `adguardhome`, and `vector` all run with `DynamicUser=yes` and `StateDirectory={kea,AdGuardHome,vector}`; `unbound`, `redis`, `goaccess`, and `tailscaled` run with `DynamicUser=no`; 8 timers active (`nix-gc.timer` runs Mondays); `node_security_unowned_files{host="yirukou"} == 0` on the clean Ext4 root (zero rootless podman containers).
- **Deploy 1 live-verified 2026-12-09** (`system-241-link`, `ai-ssh yirukou journalctl -u yirukou-impermanence-prep`): `store-db-ok`, `/var/lib/{AdGuardHome,kea,vector}` confirmed symlinks into `private/`, all 13 persisted dirs and 5 files present with expected ownership/modes (`acme:acme`, `chrony:chrony 0750`, `nginx:nginx`, `private 0700`, `redis:redis 0700`, `tailscale 0700`, `unbound:unbound`), `keys-sync-ok` (`/keys` `0755`, `ssh`/`sops` `0700`, `mtls` `0750 root:mtls`), disk 9.0 GiB used / 204 GiB free (5%: `/nix` 5.5 GiB, `/var/cache/vulnix` 1.2 GiB, `/var/log` 360 MiB), 4 textfiles (`gateway_failover`, `security_crypto`, `security_cve`, `security_fast`), 8 timers, zero failed units. Operational verification pending: Deploy 2 post-reboot acceptance checks.

______________________________________________________________________

## Current State

1. **Root layout** (`nvme0n1p2` is the whole ext4 filesystem, not just `/`):
   - `nvme0n1p1` (1 GiB): EFI System Partition (`/boot`, VFAT, UUID `7B94-F350`).
   - `nvme0n1p2` (~239 GiB): Ext4 root, UUID `685d4cb2-aba3-44d5-b9ba-20a9692ff385`.
   - `nvme0n1p3` (~9 GiB): swap, UUID `29757075-8a2d-4171-af0f-1027608f9641`.
1. **The store and service state need no moves.** Mounting `nvme0n1p2` at `/persist` shifts the entire filesystem in place: `<disk>/nix` becomes `/persist/nix`, `<disk>/var/lib/tailscale` becomes `/persist/var/lib/tailscale`, `<disk>/etc/machine-id` becomes `/persist/etc/machine-id`. `keys/` is the only directory whose path changes meaning, because the convention is `/persist/keys` while the pre-cutover disk path is `<disk>/persist/keys` (Decision 3).
1. **Deployment lane** ([configuration.nix:26](../../../hosts/yirukou/configuration.nix)): `system.disableInstallerTools = true`, so `nixos-rebuild` does not exist on the host. Deploys run from `yifuwuqi` via `ci/deploy.sh <switch|boot> yirukou` (`nix/deploy.nix`), as root over key-based SSH. `ci/deploy.sh` evaluates `.#` directly from the tracked working tree (a dirty tree skips CI's clean-HEAD Attic eval cache and builds locally; `ci/deploy.sh gate` requires committed+cached `HEAD`). `sudo` is disabled fleet-wide.
1. **Repository pre-alignment**: [keys.nix](../../../secrets/keys.nix) defines `keysFolder = "/persist/keys"`; `modules/services/ssh` asserts the host key exists before `sshd` starts; [sops.nix](../../../secrets/sops.nix) reads `defaultSopsFile` and `age-pq.key` from the same folder (`sops-install-secrets.service`); `modules/services/mtls` reads `/persist/keys/mtls/`; `modules/services/adguardhome.nix` reads `/persist/keys/adguardhome/rewrites.yaml`.
1. **Monitoring that must survive**:
   - `services.security-monitor` writes `${nodeTextfileDir}` = `/var/lib/prometheus-node-exporter/textfile` ([monitoring.nix](../../../modules/addresses/monitoring.nix)) and keeps the NVD database in `/var/cache/vulnix` ([security-monitor/default.nix](../../../modules/services/monitoring/security-monitor/default.nix)).
   - The CVE scan's unowned-file sweep starts at `unownedSweepRoot` and uses `-xdev` ([cve-scan.sh:245](../../../modules/services/monitoring/security-monitor/scripts/cve-scan.sh)).
   - Exporter state is otherwise `RuntimeDirectory`-only; `nginx` uses `/var/log/nginx`, `/var/cache/nginx`, `/var/lib/nginx`; `vector` is `DynamicUser` with `StateDirectory = vector`.
1. **`DynamicUser` state**: `kea-dhcp4-server`, `adguardhome`, and `vector` all run `DynamicUser=yes` (confirmed live on `yirukou` 2026-12-09), keeping state under `/var/lib/private/<name>` behind systemd-managed symlinks at `/var/lib/<name>`. Deploy 1 asserts the on-disk symlinks before cutover.
1. **Generational rollback is time-boxed**: `boot.loader.systemd-boot.configurationLimit = 10` plus `nix.gc --delete-older-than 7d` ([configuration.nix:70](../../../hosts/yirukou/configuration.nix)) means Deploy 1's persistent-root generation disappears about seven days after Deploy 2.

______________________________________________________________________

## Decisions

### 1. Root on tmpfs, existing Ext4 mounted at `/persist`

Mount `/` as a 2 GiB tmpfs and the whole existing Ext4 filesystem at `/persist`. Zero repartitioning, zero formatting, and selecting generation N-1 (Deploy 1) in `systemd-boot` boots straight back into the persistent Ext4 root.

### 2. Initrd-critical binds declared as `fileSystems`, the rest by impermanence

`/nix`, `/var/log` and `/var/lib/nixos` are in `utils.pathsNeededForBoot`, so they must exist *inside the initrd*. The impermanence module generates those initrd mounts (`boot.initrd.systemd.mounts`) with `DefaultDependencies = false` and no dependency on the `/persist` mount, whereas a `fileSystems` entry with `depends = [ "/persist" ]` renders `x-systemd.requires-mounts-for=/sysroot/persist` through the fstab generator. Declaring the initrd-critical binds as `fileSystems` buys explicit ordering and leaves `environment.persistence` for stage-2 paths only.

`/var/log` must be an initrd bind anyway: `services.journald` is `Storage = "persistent"` with `SystemMaxUse = 800M`, so the journal lives under `/var/log/journal`.

`/etc/machine-id` stays in `environment.persistence."/persist".files` (resolving Q1): `initrd-nixos-activation` runs `persist-files` before `initrd-switch-root`, so `/etc/machine-id` is already bind-mounted before stage-2 PID 1 and `systemd-journald` start. Verified in `yirukou-storage` across two reboots (single `/var/log/journal/<machine-id>` directory, uninterrupted `journalctl --list-boots`).

### 3. Dual-layout key staging (`/keys` copy, never move)

Sync `/persist/keys/` → `/keys/` atomically and idempotently (`rsync -a --delete /persist/keys/ /keys/` + `diff -rq`) while `/` is still persistent Ext4. **Copy, never move or symlink**: live persistent-root services and rollback generation N-1 read `<disk>/persist/keys`, while the cutover generation mounts `nvme0n1p2` at `/persist` so `<disk>/keys` appears at `/persist/keys` and the legacy `<disk>/persist/keys` lands at `/persist/persist/keys` (read by N-1 only). A symlink fails either way (absolute becomes self-referential under `/persist`; relative crosses a mount point).

### 4. Three-deploy rollout (Prep `switch` → Cutover `boot` + reboot → Cleanup `switch`)

Drive every on-disk preparation and cleanup step declaratively through three focused deploys on `yirukou`:

1. **Deploy 1 — Prep (`switch`)**: keeps Ext4 `/` active via `hosts/yirukou/storage/prep.nix` and `unownedSweepRoot = "/"` while landing shared plumbing (`impermanence` input, `storage/{default.nix,test.nix}`, `unownedSweepRoot` option, `yirukou-storage` VM test). Runs a guarded oneshot (`yirukou-impermanence-prep.service`, `ConditionPathIsMountPoint = "!/persist"`) plus `systemd.tmpfiles.rules` (`f` rules) to pre-create absent optional persisted files, assert UUID-resolved disk/store/`DynamicUser` preconditions (failing loud triggers `deploy-rs` magicRollback), sync `/persist/keys/` → `/keys/`, and log the non-secret baseline to the journal (readable via `ai-ssh yirukou journalctl -u yirukou-impermanence-prep`). Nothing is deleted in Deploy 1 so rollback to prior generations stays intact — and Deploy 1 itself becomes the staged N-1 rollback target for Deploy 2.
1. **Deploy 2 — Cutover (`boot` + reboot, never `switch`)**: isolated storage-only diff on `yirukou` (swaps `./storage/prep.nix` → `./storage`, sets `unownedSweepRoot = "/persist"`, and enables `boot.initrd.systemd.emergencyAccess = true` for this generation only — see Decision 9). The running kernel cannot pivot `/` from a block device to tmpfs, so only `ci/deploy.sh boot yirukou` + reboot is valid. Verified across two reboots (Boot 1 layout/services + Boot 2 canary).
1. **Deploy 3 — Cleanup & retirement (`switch`, after ~7-day burn-in)**: waits for a full weekly cycle of timers (`logrotate`, `fstrim`, `acme-renew`, daily `security-audit-cve`) and the ~7-day `nix-gc` rollback window so Deploy 1 remains a single-entry `systemd-boot` rollback until proven. Deletes `storage/prep.{nix,sh}`, removes Deploy 2's temporary `boot.initrd.systemd.emergencyAccess = true`, removes legacy `/persist/persist` via `systemd.tmpfiles.rules` (`"R /persist/persist - - - -"`, executed immediately on `switch` by `systemd-tmpfiles-resetup`, never touching `/persist/keys`), updates host/roadmap docs, and retires this plan.

### 5. Monitoring and the CVE scan stay on `yirukou`

`/var/cache/vulnix`, `/var/lib/prometheus-node-exporter` and `/var/lib/systemd/timers` are persisted. Because the tmpfs root turns `find / -xdev` into a sweep of RAM, `services.security-monitor.unownedSweepRoot` defaults to `"/"` (kept in Deploy 1) and flips to `"/persist"` in Deploy 2 (Decision 7).

### 6. Service state persisted

- `/var/lib/{acme,ai-ssh,tailscale,unbound,redis,goaccess,chrony,private,prometheus-node-exporter}`
- `/var/lib/systemd/{coredump,timers}`
- `/var/cache/vulnix`
- `/var/log` (initrd bind, Decision 2)
- `/var/lib/nixos` (initrd bind; keeps uid/gid allocation stable for `nix-builder`, `ai`, and every `DynamicUser` peer), plus `/etc/machine-id`, `/var/lib/logrotate.status`, and `/var/lib/systemd/random-seed` as files.
- Homes: `yi` (`.ssh` 0700, `.config/sops` 0700, `the.files`), `root` (`.ssh` 0700, `.config/sops` 0700), plus `.bash_history` for both.

`/var/lib/systemd/network` is deliberately **not** persisted: systemd's default `DUIDType=vendor` derives the DHCP DUID from the persisted machine-id, leaving that directory empty. The WAN lease check confirms the derivation holds after cutover.

### 7. Sweep root as a module option

`find / -xdev` cannot see `/persist`, `/nix`, or any bind mount from a tmpfs root, so the unowned-file sweep would miss every real file on disk. `services.security-monitor.unownedSweepRoot` defaults to `"/"` and is set to `"/persist"` on `yirukou` in Deploy 2; prune paths and histogram field depth derive from it. Because `yirukou` runs no rootless podman and already measures `node_security_unowned_files{host="yirukou"} == 0` on Ext4 `/`, Deploy 2 proves the sweep root via the rendered `--sweep-root /persist` argument plus a controlled unowned canary on `/persist` (rather than expecting a non-zero steady-state count).

### 8. Prove the layout in a VM test before touching the router

`pkgs.testers.runNixOSTest` (`yirukou-storage` in `nix/checks.nix`) imports `hosts/yirukou/storage/default.nix` directly with persistent journald enabled, boots tmpfs root + ext4 `/persist`, reboots twice, and asserts every bind, canary survival, `0700` modes, `ext4` bind mounts on `/etc/machine-id` and `/var/lib/logrotate.status`, single-ID `/var/log/journal`, and continuous `journalctl --list-boots`. It stays green throughout all three deploys because `storage/default.nix` stays intact while Deploy 1 imports `storage/prep.nix`.

### 9. Stage-1 observability without new credentials (`emergencyAccess` in Deploy 2 only)

Enable `boot.initrd.systemd.emergencyAccess = true` on `yirukou` for Deploy 2 only and remove it in Deploy 3 (resolving Q2). Hashed-password `emergencyAccess` is rejected (adds a credential and writes its hash into world-readable `/nix/store`). On `yirukou`, `lanzaboote = false` and `boot.loader.systemd-boot.editor = true`, so physical console already permits kernel cmdline edits; temporary `emergencyAccess = true` introduces no new credentials, spawns nothing on healthy boots, and provides live console `journalctl`/`findmnt`/`systemctl status` if stage 1 ever stalls before `/var/log` mounts.

______________________________________________________________________

## Architecture & Storage Layout

```mermaid
flowchart TD
    ROOT["/ tmpfs 2G, wiped every boot"]
    ROOT --> PERSIST["/persist ext4 nvme0n1p2 (neededForBoot)"]
    ROOT --> BOOT["/boot vfat nvme0n1p1"]
    ROOT --> NIX["/nix bind to /persist/nix"]
    ROOT --> VLOG["/var/log bind to /persist/var/log"]
    ROOT --> VNIXOS["/var/lib/nixos bind to /persist/var/lib/nixos"]

    PERSIST --> PKEYS["keys/ (sshd, sops, mtls, adguard rewrites)"]
    PERSIST --> PLEGACY["persist/keys (Deploy 1 N-1 rollback only; removed in Deploy 3)"]
    PERSIST --> PPRIV["var/lib/private 0700 (AdGuardHome, kea, vector)"]
    PERSIST --> PVAR["var/lib/{acme,ai-ssh,tailscale,unbound,redis,goaccess,chrony}"]
    PERSIST --> PSYS["var/lib/systemd/{coredump,timers}"]
    PERSIST --> PMON["var/lib/prometheus-node-exporter, var/cache/vulnix"]
    PERSIST --> PHOME["home/yi, root"]
```

______________________________________________________________________

## Phases

### Deploy 1 — Prep (`switch` on persistent-root `yirukou`)

Target plumbing already landed in the staged tree (2026-12-08 / 2026-12-09):

- [x] `(AI)` Add `impermanence` input to `flake.nix`/`flake.lock` and wire `inputs.impermanence.nixosModules.impermanence` to `yirukou` via `mkNixosHost`.
- [x] `(AI)` Create `hosts/yirukou/storage/default.nix` (target tmpfs `/` + `/persist` + 3 initrd binds + persistence list) and `hosts/yirukou/storage/test.nix`, wire `yirukou-storage` in `nix/checks.nix`, and prove it across two reboots (including persistent journald continuity and `ext4` file binds).
- [x] `(AI)` Remove the generated `"/"` entry from `hosts/yirukou/hardware.nix` (owned by `storage/` from Deploy 1 onward).
- [x] `(AI)` Add `services.security-monitor.unownedSweepRoot` (default `"/"`) in `modules/services/monitoring/security-monitor/default.nix` and thread `--sweep-root` through `cve-scan.sh`.
- [x] `(AI)` Update `docs/src/hosts/yirukou.md` (link to this plan) and `docs/src/services/monitoring.md` (`unownedSweepRoot`).

Prep-deploy staging (runs on live persistent-root `yirukou`, zero manual SSH):

- [x] `(AI)` Create `hosts/yirukou/storage/prep.nix` and `hosts/yirukou/storage/prep.sh`:

  - Defines `rootDevice = "/dev/disk/by-uuid/685d4cb2-aba3-44d5-b9ba-20a9692ff385"` once (used for `fileSystems."/"` and passed as argument to `prep.sh`).
  - Pre-creates absent optional persisted files via `systemd.tmpfiles.rules` (`f` creates only if missing, never truncates):
    - `f /var/lib/logrotate.status 0644 root root -`
    - `f /root/.bash_history 0600 root root -`
    - `f /home/yi/.bash_history 0600 yi yi -`
  - Defines `systemd.services.yirukou-impermanence-prep` (`Type = "oneshot"`, `RemainAfterExit = true`, `wantedBy = [ "multi-user.target" ]`, `after = [ "local-fs.target" "systemd-tmpfiles-setup.service" "systemd-tmpfiles-resetup.service" "sysinit-reactivation.target" "tailscaled.service" ]`, `unitConfig.ConditionPathIsMountPoint = "!/persist"`) using `pkgs.writeShellApplication` (`coreutils`, `diffutils`, `jq`, `rsync`, `tailscale`, `util-linux`):
    - Resolves `rootDevice` via `readlink -f`, asserts `/` and `/nix/store` back onto that Ext4 block device, and asserts `/nix/var/nix/db/db.sqlite` exists (pre-cutover path on Ext4 `/`).
    - Asserts `/var/lib/AdGuardHome`, `/var/lib/kea`, and `/var/lib/vector` are live symlinks into `private/`, and all critical persisted state paths exist (`/persist/keys/{ssh,sops}`, `/var/lib/{acme,tailscale,private,unbound,redis,goaccess,chrony,prometheus-node-exporter}`, `/var/lib/systemd/{coredump,timers,random-seed}`, `/var/cache/vulnix`, `/etc/machine-id`, `/var/lib/logrotate.status`, `/root/.bash_history`, `/home/yi/.bash_history`). Optional client dirs (`ai-ssh`, `.config/sops`, `the.files`) are non-fatal: impermanence creates them at boot.
    - Copies/syncs `/persist/keys/` → `/keys/` idempotently: `install -d -m 0755 -o root -g root /keys && rsync -a --delete /persist/keys/ /keys/` and verifies `diff -rq /persist/keys /keys >/dev/null` (never prints key contents or filenames under `/keys/{ssh,sops,mtls}`).
    - Logs the non-secret pre-cutover baseline to the journal: `df -h /`, `du -sh /nix /var/cache/vulnix /var/log`, `cat /etc/machine-id`, `tailscale` node ID (non-fatal if offline during a future rollback), `ls -1 /var/lib/prometheus-node-exporter/textfile`, `ls -ld /keys /keys/ssh /keys/sops /keys/mtls`, and `readlink /var/lib/{AdGuardHome,kea,vector}`.

- [x] `(AI)` Point `hosts/yirukou/configuration.nix` at `./storage/prep.nix` (instead of `./storage`) and keep `services.security-monitor.unownedSweepRoot` at its default `"/"` in `hosts/yirukou/services.nix`. Verified 2026-12-09: `nix fmt -- --fail-on-change`, eval assertions (`ext4 /`, no `/persist` mount, `persistenceKeys = []`, `unownedSweepRoot = "/"`), `nix flake check --no-build`, `yirukou` toplevel build, and `checks.x86_64-linux.yirukou-storage` VM test green.

- [x] `(User)` Run Deploy 1 from `yifuwuqi` (done 2026-12-09, `system-241-link`):

  ```bash
  ci/deploy.sh switch yirukou
  ```

  Safe live switch: `/` stays Ext4, and any failed prep assertion aborts activation and triggers `deploy-rs` magicRollback.

- [x] `(AI)` Verify Deploy 1 via `ai-ssh yirukou systemctl status yirukou-impermanence-prep` and `ai-ssh yirukou journalctl -u yirukou-impermanence-prep` (done 2026-12-09): `active (exited) 0/SUCCESS`, `store-db-ok`, `keys-sync-ok`, `/var/lib/{AdGuardHome,kea,vector} -> private/*`, 204 GiB free (5% used), 4 textfiles, 8 timers, zero failed units; baseline logged in journal.

### Deploy 2 — Impermanence Cutover (`boot` + reboot)

Keep Deploy 2 isolated to storage-only changes on `yirukou` so selecting generation N-1 (Deploy 1) reverts only the storage layout.

- [x] `(AI)` Switch `hosts/yirukou/configuration.nix` from `./storage/prep.nix` to `./storage`, set `services.security-monitor.unownedSweepRoot = "/persist"` in `hosts/yirukou/services.nix`, and set `boot.initrd.systemd.emergencyAccess = true` in `hosts/yirukou/boot.nix` for this generation only (Decision 9; removed in Deploy 3).

- [x] `(AI)` Re-prove gates on the exact tree to deploy (verified 2026-12-09, `flake.lock` untouched): `nix fmt -- --fail-on-change` (0 changes), rendered fstab verified (`/` tmpfs, `/persist` ext4, 3 binds with `x-systemd.requires-mounts-for=/sysroot/persist`), `nix flake check --no-build`, `yirukou` toplevel build (`31bjxmc26vks5ssy6jyfnl03jj9p3g0n-nixos-system-yirukou-...`), and `checks.x86_64-linux.yirukou-storage` green.

- [x] `(User)` Stage the boot generation from `yifuwuqi` (**never `switch`** — the running kernel cannot pivot `/` from a block device to tmpfs), confirm the default boot entry, and reboot (done 2026-12-09: `system-243-link` / `nixos-e4d9a9ea…conf`, N-1 `system-242-link` / `nixos-4ca0fd46…conf`):

  ```bash
  ci/deploy.sh boot yirukou
  ssh -p 24212 root@yirukou 'ls -1t /boot/loader/entries | head -3; grep -H . /boot/loader/loader.conf'
  ssh -p 24212 root@yirukou 'systemctl reboot'
  ```

- [x] `(AI)` Run Boot 1 verification via `ai-ssh yirukou` (done 2026-12-09): `system-243-link` booted; `/` `tmpfs` (`size=2097152k,mode=755`), `/persist` `ext4 /dev/nvme0n1p2`, all 3 initrd binds + 5 `ext4` file binds + all persisted dirs mounted; zero failed units; all 10 core daemons active; `machine-id` matches Deploy 1 baseline; single `/var/log/journal/<machine-id>` dir and continuous `journalctl --list-boots`; zero mount/activation errors; primary + fallback WAN routes active; 8 timers intact with preserved `LAST` stamps; `security-audit-cve` passes `--sweep-root /persist`; LAN DNS (`142.250.78.174`), DoH (`400`), and Tailscale peer (`n7JE2ZJdRg11CNTRL`, online, `10.42.0.0/24` + exit node) green.

- [x] `(User)` Complete root-only Boot 1 checks (`df -h / /persist`, `free -m`, `/var/lib/kea/dhcp4.leases`, ACME cert mtime, Tailscale node ID) and run the Boot 2 canary reboot (done 2026-12-09: `/` `1.5M`/2G, `/persist` `199G` free, `6347 MiB` RAM avail, ACME cert mtime `2026-12-06 18:26:28`, DNSSEC `ad`, canary `PASSED`):

  ```bash
  ssh -p 24212 root@yirukou 'touch /root/volatile-canary /persist/persistent-canary /var/log/persistent-log-canary && systemctl reboot'
  ssh -p 24212 root@yirukou '[ ! -e /root/volatile-canary ] && [ -f /persist/persistent-canary ] && [ -f /var/log/persistent-log-canary ] && rm -f /persist/persistent-canary /var/log/persistent-log-canary && echo PASSED'
  ```

- [x] `(AI)` Re-run `ai-ssh yirukou` mount/service/machine-id/journald checks after Boot 2 (done 2026-12-09, boot `14d449b3…`: `system-243-link`, `/` tmpfs + `/persist` ext4 + all binds, zero failed units, all 10 daemons active, single `/var/log/journal/<machine-id>` continuous across boots `-4..0`, LAN DNS/DoH `400`, Tailscale online, Prometheus `up == 1` across all 11 jobs).

- [ ] `(AI)` Confirm in Prometheus after the next daily CVE scan (17:40 -03) that `node_security_cve_last_scan_success{host="yirukou"} == 1` and `node_security_unowned_files{host="yirukou"} == 0` (with `--sweep-root /persist` active; optionally prove detection via a temporary unowned canary on `/persist`).

### Deploy 3 — Cleanup & Plan Retirement (`switch`, after ~7-day burn-in)

Wait ~7 days across a full weekly timer cycle (`logrotate`, `fstrim`, `acme-renew`, daily `security-audit-cve`) until `nix-gc` retires Deploy 1's persistent-root generation. Removing `/persist/persist` earlier destroys the only key tree generation N-1 can read.

- [ ] `(AI)` Confirm rollback window closed via `ai-ssh yirukou ls -la /nix/var/nix/profiles` (or explicit user sign-off to retire N-1 early).

- [ ] `(AI)` Clean up the repository for final steady state:

  - Delete `hosts/yirukou/storage/prep.nix` and `hosts/yirukou/storage/prep.sh`.
  - Remove `boot.initrd.systemd.emergencyAccess = true` from `hosts/yirukou/boot.nix`.
  - Add `"R /persist/persist - - - -"` to `systemd.tmpfiles.rules` in `hosts/yirukou/storage/default.nix`: `systemd-tmpfiles-resetup` removes `/persist/persist` (legacy duplicate keys) recursively on `switch` without following symlinks and never touches `/persist/keys`, acting as an ongoing no-op guard afterward.
  - Update `docs/src/hosts/yirukou.md` (present-tense tmpfs + `/persist` layout) and `docs/src/plans/architecture-rollout-plan.md` (mark impermanence complete).
  - Verify `nix fmt -- --fail-on-change`, `nix flake check --no-build`, `nix develop -c nixos-rebuild dry-build --flake .#yirukou`, and `nix build --no-link .#checks.x86_64-linux.yirukou-storage`.

- [ ] `(User)` Run Deploy 3 from `yifuwuqi` and verify legacy keys are gone while active keys remain intact:

  ```bash
  ci/deploy.sh switch yirukou
  ssh -p 24212 root@yirukou '[ ! -e /persist/persist ] && [ -d /persist/keys/ssh ] && [ -d /persist/keys/sops ] && echo CLEANUP_OK'
  ```

  Optional manual hygiene (strictly allowlisted dead OS-root directories from pre-cutover `/`; **never** wildcard-delete `/persist/{keys,nix,var,etc,home,root}`):

  ```bash
  ssh -p 24212 root@yirukou 'rm -rf /persist/{bin,boot,dev,lib,lib64,mnt,opt,proc,run,sbin,srv,sys,tmp,usr}'
  ```

- [ ] `(AI)` Verify zero failed units and clean `systemd-tmpfiles-resetup` via `ai-ssh yirukou`, then delete `docs/src/plans/impermanence-yirukou-plan.md` to retire this plan.

______________________________________________________________________

## Rollout Order

Fleet sequencing is defined by the [Architecture Security Rollout](architecture-rollout-plan.md). Deploy 2 is a dedicated `yirukou` boot release: never bundle another `yirukou` feature lane into Deploy 2 so rollback to Deploy 1 reverts only the storage layout.

```mermaid
flowchart LR
    D1["Deploy 1: Prep (switch)\nExt4 / + sync /keys + baseline"]
    D2["Deploy 2: Cutover (boot + 2 reboots)\ntmpfs / + /persist + sweep root + emergencyAccess"]
    WAIT["~7d burn-in / nix-gc"]
    D3["Deploy 3: Cleanup (switch)\ndrop prep + emergencyAccess + R /persist/persist + retire plan"]

    D1 --> D2 --> WAIT --> D3
```

### Cross-Plan Dependencies

- **Fleet sequence**: [Architecture Security Rollout](architecture-rollout-plan.md) is the canonical dependency order.
- **VPN to LAN**: the subnet router keeps its node key and approved route only if `/var/lib/tailscale` is persisted; confirmed by the tailscale acceptance check.
- **Service Security**: its gates read `/var/cache/vulnix` and `/var/lib/prometheus-node-exporter`; both are persisted, and Decision 7 keeps the sweep honest.
- **mTLS**: the deployed resolver hop (`yifuwuqi` resolving over DoT to `yirukou`'s AdGuard) stays intact across all three deploys; Deploy 1's `rsync` stages `/persist/keys/mtls/` alongside SSH/SOPS/AdGuard keys. If any key rotates during the burn-in window between Deploy 2 and Deploy 3, only `/persist/keys` receives it (not legacy `/persist/persist/keys`).
- **Release isolation**: Deploy 2 carries no `yirukou` changes from other plans.

______________________________________________________________________

## Rollback Strategy

1. **Deploy 1 failure**: `ci/deploy.sh switch yirukou` runs under `deploy-rs` `magicRollback`; any failed prep assertion reverts automatically to the prior Ext4 generation.
1. **Deploy 2 failure (network reachable)**: `systemctl reboot --boot-loader-entry=<entry>.conf`, with `<entry>` from `ls -1t /boot/loader/entries` (the Deploy 1 generation).
1. **Deploy 2 failure (network down / console)**: if stage 1 stalls into `emergency.target`, inspect with `journalctl` / `findmnt` / `systemctl status` (enabled for Deploy 2 only, Decision 9), then reboot and select generation N-1 (Deploy 1) at the `systemd-boot` menu (5 s timeout).
1. **Generation N-1 (Deploy 1)** mounts `nvme0n1p2` as `/`, reads untouched `/persist/keys`, and leaves all service data at its original path. Nothing on disk was moved or deleted — only `/keys` (copy) and optional empty files were added.
1. **Diagnose**: `journalctl -b -1 -u initrd-nixos-activation -u '*.mount' -u local-fs.target`.

**The rollback window is bounded**: `nix.gc --delete-older-than 7d` removes Deploy 1's generation, and Deploy 3 removes `/persist/persist`. After either, reverting to Ext4 `/` requires reinstalling the previous configuration rather than picking a boot entry.

______________________________________________________________________

## Verification per Host

Run after Deploy 2 reboots into the impermanence generation. Most checks run read-only via `ai-ssh yirukou`; only disk/RAM/lease/ACME/canary checks need root SSH.

- [x] **Mount hierarchy** (`ai-ssh yirukou cat /proc/self/mountinfo`, verified across Boots 1 and 2):

  - `/ tmpfs none` (`size=2097152k`, `mode=755`)
  - `/persist ext4 /dev/nvme0n1p2`
  - `/nix`, `/var/log`, `/var/lib/nixos`: `ext4 /dev/nvme0n1p2[<target>]` (fsroot inside backing ext4)
  - Stage-2 binds present for `/etc/machine-id`, `/var/lib/tailscale`, `/var/lib/private`, `/var/lib/acme`, `/var/lib/prometheus-node-exporter`, `/var/cache/vulnix`, etc.

- [x] **Space and RAM** (root SSH, verified 2026-12-09: `/` `1.5M`/2.0G, `/persist` `199G` free, `6347 MiB` RAM avail, `0` swap):

  ```bash
  df -h / /persist
  findmnt -no SOURCE /var/cache/vulnix
  free -m
  ```

  Expected: `/` shows 2.0 G with small usage; `/var/cache/vulnix` resolves under `/persist`; available memory leaves headroom above the 2026-11-08 baseline of 852 MB anonymous.

- [x] **Boot ordering & journald continuity** (`ai-ssh yirukou`, verified Boots 1 & 2): `systemctl list-units --state=failed` empty; `journalctl -b -p err` shows no failed `.mount` unit and no `nixos-activation` failure; `journalctl --list-boots` stays continuous with no transient machine-id split.

- [x] **WAN routing and failover** (`ai-ssh yirukou`, verified Boots 1 & 2): `ip route show`; `systemctl is-active wan-monitor`.

- [x] **Core daemons** (`ai-ssh yirukou`, verified Boots 1 & 2): `systemctl is-active kea-dhcp4-server adguardhome unbound redis nginx tailscaled vector chronyd sops-install-secrets.service`.

- [x] **DHCP leases** (verified 2026-12-09: Kea loaded persisted `/var/lib/kea/dhcp4.leases.2` + `dhcp4.leases` cleanly).

- [x] **`DynamicUser` state** (verified via Deploy 1 symlinks + Boot 1/2 active daemons and `/var/lib/private` mount).

- [x] **DNS and DNSSEC** (verified 2026-12-09: `dig @10.42.0.1` resolved, `dig @127.0.0.1 -p 5335 cloudflare.com +dnssec` returned `NOERROR` + `ad`).

- [x] **TLS and proxy allowlist** (verified 2026-12-09: ACME cert mtime unchanged `2026-12-06 18:26:28`; DoH `https://dns.aset.love/dns-query` returned `400`).

- [x] **Tailscale identity** (verified Boots 1 & 2: same node ID `n7JE2ZJdRg11CNTRL`, `Online: true`, advertising `10.42.0.0/24` + exit node, no re-authentication).

- [ ] **Security monitor**: `/var/lib/prometheus-node-exporter/textfile` carries `security_cve.prom`, `security_fast.prom`, `security_crypto.prom`, and `gateway_failover.prom`; `security-audit-cve` passes `--sweep-root /persist` (confirmed 2026-12-09); pending post-cutover daily CVE scan at 17:40 -03 (`node_security_cve_last_scan_success{host="yirukou"} == 1` and `node_security_unowned_files{host="yirukou"} == 0`).

- [x] **Secrets, machine-id, and host key** (verified Boots 1 & 2: `sops-install-secrets.service` active; `/etc/machine-id` matches Deploy 1 baseline; SSH host fingerprint unchanged).

- [x] **Timers** (`ai-ssh yirukou`, verified 2026-12-09): `systemctl list-timers --all` matches the Deploy 1 baseline; nothing fired spuriously at boot.

- [x] **Canary (Boot 2)** (verified 2026-12-09: `PASSED` — `/root/volatile-canary` vanished, `/persist/persistent-canary` and `/var/log/persistent-log-canary` survived and were removed).

______________________________________________________________________

## Open Questions

None — resolved 2026-12-09:

- **Q1 (journald split on stage-2 `/etc/machine-id` bind)**: closed by primary-source trace (`initrd-nixos-activation` runs `persist-files` before `initrd-switch-root`) and VM proof in `yirukou-storage` (Decision 2).
- **Q2 (`boot.initrd.systemd.emergencyAccess` for Deploy 2)**: closed — `true` in Deploy 2 only, removed in Deploy 3 (Decision 9; zero new credentials).
