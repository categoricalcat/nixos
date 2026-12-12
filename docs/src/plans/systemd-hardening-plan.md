# Systemd Hardening, Completeness, and Filesystem Confinement

## Status: PLANNED — decisions locked 2026-12-12; awaiting plan review before Phase 1

## Objective

Close the six operational hardening gaps identified against [Lantian's "Hardening NixOS after I got hacked"](https://lantian.pub/en/article/modify-computer/hardening-nixos-after-i-got-hacked.lantian/) ("assume any exposed service can be RCE'd; contain blast radius via full systemd hardening, completeness assertions, and per-service filesystem confinement") without breaking running services: tighten `modules/hardening.nix` `baseline`, cover uninventoried custom units via a pure-eval completeness contract + canonical duplicate-`BindPaths` guard, and introduce VM-tested per-service filesystem confinement (`systemd.services.<name>.confinement`) starting with nginx on `yirukou` and `yifuwuqi`.

## Current state

Audited against the 2026-12-12 tree (`1688e19`) via live `nix eval` and `systemd.exec(5)`:

- **Already covered beyond the post**: `security.sudo.enable = false` (`fleet-baseline`), key-only/ForceCommand/PQ SSH containment (`ai-gate`, `nix-builder`, `crypto-ssh`), WAN `edge-no-tcp` (UDP 51820 only) + Authelia `auth-gate` + `proxy-allowlist`, per-OCI-container pinned UID/GID (`container-identity`), and central Loki + fail2ban + `security-monitor` (single-site log risk on `yifuwuqi` remains out-of-scope background).
- **Baseline & inventory (`modules/hardening.nix`, `nix/checks/contracts/fleet.nix`)**:
  - `baseline` sets 21 keys (`CapabilityBoundingSet = ""`, `NoNewPrivileges = true`, `ProtectSystem = "strict"`, `ProtectHome = true`, `PrivateTmp = true`, `PrivateDevices = true`, `ProtectClock/Hostname/KernelLogs/KernelModules/KernelTunables/ControlGroups`, `ProtectProc = "invisible"`, `RestrictAddressFamilies`, `RestrictNamespaces`, `RestrictRealtime`, `RestrictSUIDSGID`, `LockPersonality`, `MemoryDenyWriteExecute`, `SystemCallArchitectures = "native"`, `SystemCallFilter = [ "@system-service" "~@privileged" ]`).
  - Missing from `baseline`: `AmbientCapabilities = ""`, `ProcSubset = "pid"`, `PrivateMounts = true`, `RemoveIPC = true`, `SystemCallErrorNumber = "EPERM"`.
  - Redundant per-unit declarations exist today: `docs/service.nix:19` (`SystemCallErrorNumber = "EPERM"`), `hosts/yirukou/goaccess.nix:21` (`AmbientCapabilities = ""`), `packages/arr/services.nix:121` (`RemoveIPC = true`).
  - `packages/arr/test.nix:28-57` duplicates the 21-key `baseline` inline as `testHardening` instead of importing `(import ../../modules/hardening.nix).baseline` like `packages/gateway-failover/test.nix:48`.
  - `modules/services/monitoring/promtail.nix:69` sets `AmbientCapabilities = lib.mkForce ""` to beat nixpkgs's default `vector` grant; `packages/gateway-failover/default.nix:191` sets `AmbientCapabilities = [ "CAP_NET_ADMIN" "CAP_NET_RAW" ]`.
  - `hardening-baseline` (`nix/checks/contracts/fleet.nix:89-137`) validates only the opt-in `modules/hardening.nix` inventory (19 units on `yifuwuqi` — 17 checked + 2 exempt `cockpit`/`podman` — 4 on `yirukou`, 4 on `yitaishi`) and fails on stale `minus` entries that still satisfy `baseline`.
- **Uninventoried custom units (live eval 2026-12-12)**:
  - `prometheus-adguard-exporter` (`modules/services/monitoring/adguard-exporter/default.nix`) is a custom long-running unit on `yirukou` that hand-rolls 23 hardening lines without spreading `systemdHardening`, omits `ProtectProc` and `SystemCallFilter`, and is absent from `modules/hardening.nix`.
  - `soularr` (`packages/arr/slskd.nix:179`) is a custom timer-triggered `Type = "exec"` unit on `yifuwuqi` that spreads `cfg.systemdHardening` but is absent from `modules/hardening.nix` (not in `wantedBy`, started by `timers.soularr`).
  - All other enabled non-template, non-`oneshot`/`dbus`, non-`systemd-*`/`podman-*`/`docker-*`/`nix-*`/`acme-*` units with `wantedBy`/`requiredBy`/`upheldBy` are upstream NixOS modules (35 on `yifuwuqi`, 20 on `yirukou`, 19 on `yitaishi`); timer-triggered non-`oneshot`/`dbus` upstream units add `fstrim` and `fwupd-refresh` on `yifuwuqi`, and `fstrim` on `yitaishi`.
  - Inventoried units outside the `wantedBy` + non-`oneshot` set: `arr-reconcile` (`Type = "oneshot"`, `RemainAfterExit = true`), `cockpit`/`podman` (exempt, socket-activated), and `sd-cpp` (no `wantedBy`, started by `sd-cpp-fetch`'s `OnSuccess`).
- **Shared-user IPC semantics (`systemd.exec(5)`)**:
  - `RemoveIPC = true` removes SysV/POSIX IPC owned by the unit's `User=`/`Group=` only when the *last* unit for that user/group stops (so dedicated service users such as `nginx`, shared by `nginx`, `goaccess`, and `opencode-ingress-credential`, are safe).
  - `opencode` and `dsh` run as `User = "yi"`, whose interactive sessions are not tracked as system units; stopping both agents with `RemoveIPC = true` would wipe `yi`'s interactive IPC objects.
- **Filesystem confinement (`nixpkgs/nixos/modules/security/systemd-confinement.nix`)**:
  - Zero units currently enable `confinement.enable`.
  - Upstream `nginx.service` (`nixpkgs/nixos/modules/services/web-servers/nginx/default.nix:1645-1725`) already carries `ProcSubset = "pid"`, `RemoveIPC = true`, `PrivateMounts = true`, `AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" "CAP_SYS_RESOURCE" ]`, and `Runtime/Cache/Logs/StateDirectory = "nginx"` (`RuntimeDirectory` merges cleanly with confinement's `[ "confinement/%n" ]` to `[ "confinement/%n" "nginx" ]`, verified via `extendModules`).
  - `nginx` `ExecStart` passes `-c '/nix/store/...-nginx.conf'` directly (no `/etc/nginx/nginx.conf`); `sillytavern`'s `/theme-fonts/` alias points into `/nix/store/...-maple-mono-.../share/fonts/truetype/`, already inside `nginx.conf`'s store closure.
  - `confinement.enable = true` defaults to `mode = "full-apivfs"` -> `PrivateUsers = mkDefault true` (`"self"`), which maps only `root` and the unit's own UID/GID (`nginx:nginx`) and remaps all other groups — including `SupplementaryGroups = [ "mtls" ]` — to `nobody`. That breaks reading `/persist/keys/mtls/*.key` (`root:mtls 0640`) on **both** `yirukou` and `yifuwuqi`. Additionally, any user namespace (`"self"` or `"identity"`) drops host-netns `CAP_NET_BIND_SERVICE`, blocking ports `80`/`443` on `yirukou` unless `PrivateUsers = false` or `net.ipv4.ip_unprivileged_port_start = 80`.

## Decisions

1. **Baseline additions (locked 2026-12-12)**: add all five keys to `modules/hardening.nix` `baseline`:
   - `AmbientCapabilities = ""` (`wanMonitorMinus` adds `"AmbientCapabilities"`; `vector` keeps `lib.mkForce ""` to beat upstream `services.vector`).
   - `PrivateMounts = true` (already implied by `PrivateTmp`/`ProtectSystem`/`ProtectHome`, now explicit everywhere).
   - `RemoveIPC = true` — **excluded on `User = "yi"` agents (`opencode`, `dsh`) only** via `agentMinus` (locked 2026-12-12); dedicated service users keep `RemoveIPC = true`.
   - `SystemCallErrorNumber = "EPERM"` (returns `-EPERM` instead of silent `SIGSYS` on blocked syscalls; units that drop `SystemCallFilter` keep it as a harmless no-op).
   - `ProcSubset = "pid"` — **in `baseline` with explicit `minus` entries** on runtimes that read non-PID `/proc` files (`/proc/meminfo`, `/proc/cpuinfo`, `/proc/stat`, `/proc/net`) (locked 2026-12-12): `cadvisor`, `agentMinus` (`opencode`, `dsh`), `gpuMinus` (`llama-cpp`, `sd-cpp`), `servarrMinus` (`lidarr`, `readarr`, `prowlarr`), `nodeMinus` (`arr-reconcile`, `seerr`, `sillytavern`), and `loki`. Units that do not need host `/proc` (`docs`, `docs-watcher`, `llama-cpp-idle-unload`, `sd-cpp-fetch`, `goaccess`, `vector`, `prometheus-adguard-exporter`, `smartd`, `wan-monitor`, `soularr`) inherit `ProcSubset = "pid"` (confirm `prometheus-adguard-exporter`'s Go `client_golang` `/proc/stat` behavior live; add `"ProcSubset"` to its `minus` if process metrics error).
1. **Migrate `prometheus-adguard-exporter` onto `systemdHardening` and register `soularr`**: replace `adguard-exporter`'s hand-rolled block with a `systemdHardening` spread (preserving `DynamicUser`, `WorkingDirectory = "/"`, `IPAddressDeny/Allow`, `DeviceAllow`, `RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ]`, `UMask = "0077"`), register `prometheus-adguard-exporter = { };` under `yirukou`, and register `soularr = { };` under `yifuwuqi`.
1. **Completeness contract with stale-row detection**: target set is every enabled, non-template, non-`oneshot`/`dbus`, non-`systemd-*`/`podman-*`/`docker-*`/`nix-*`/`acme-*` unit on `yifuwuqi`, `yirukou`, and `yitaishi` that has `wantedBy`/`requiredBy`/`upheldBy` **or** is triggered by an enabled `systemd.timers.*` unit. Every target unit must appear in `hardening.units.<host>` or a closed `upstreamAllowlist.<host>` map (with reasons); unlisted target units fail, and stale `upstreamAllowlist` rows (not in `targetSet \ hardening.units.<host>`) fail (leaving non-target inventoried units like `arr-reconcile`, `cockpit`, `podman`, `sd-cpp` valid).
1. **Canonical duplicate-`BindPaths` / `BindReadOnlyPaths` assertion**: pure-eval check over all `systemd.services` across all 5 hosts. Coerce string or list values (`lib.toList` + whitespace split — required because upstream `acme-setup` sets a string `BindPaths`), normalize every entry to its canonical destination path (strip leading `-`/`+` flags, take `dst` from `src:dst[:opt]`, trim trailing `/` except `/`), reject duplicates **within and across** `BindPaths` and `BindReadOnlyPaths`, and reject manual `/nix/store` or `/bin/sh` binds in `serviceConfig` on `confinement.enable` units (which `systemd-confinement.nix` already emits via a `systemd.packages` drop-in).
1. **VM-test confinement before any live deploy**: every Phase 3 confinement rollout proves service startup, TLS/mTLS handshakes, reload (including `nginx-config-reload.service` on `yirukou`), and chroot isolation (host `/nix/store` hidden beyond closure, `/persist/keys/sops` unreachable) inside a `pkgs.testers.runNixOSTest` VM test before switching production hosts.
1. **Explicit non-confinement dispositions**: `podman` (container namespaces/real `/dev`), GPU units (`llama-cpp`, `sd-cpp` — DRM render nodes), interactive agent daemons (`opencode`, `dsh` — arbitrary host tools + `bwrap`), `cadvisor` (host cgroups/namespaces), `smartd` (real block devices), and `wan-monitor` (host netns/routes/conntrack) stay unconfined with recorded reasons.

## Phases

### Phase 1 — Baseline hardening additions, `prometheus-adguard-exporter` migration, & `soularr` registration

**Acceptance criteria**:

- Affected hosts: `yifuwuqi`, `yirukou`, `yitaishi`.
- All 5 keys present in `modules/hardening.nix` `baseline`; redundant per-unit keys removed from `docs/service.nix`, `hosts/yirukou/goaccess.nix`, and `packages/arr/services.nix`; `packages/arr/test.nix` imports `(import ../../modules/hardening.nix).baseline` instead of duplicating `testHardening`.
- `prometheus-adguard-exporter` spreads `systemdHardening` and is registered under `yirukou`; `soularr` is registered under `yifuwuqi`.
- Every inventoried unit on all three hosts starts cleanly with zero new seccomp/procfs failures; `contracts`, `gateway-failover`, and `arr-vm` checks pass.

Checklist:

- [ ] `(AI)` Add `AmbientCapabilities = ""`, `PrivateMounts = true`, `RemoveIPC = true`, `SystemCallErrorNumber = "EPERM"`, and `ProcSubset = "pid"` to `modules/hardening.nix` `baseline`; add `"AmbientCapabilities"` to `wanMonitorMinus`, `"RemoveIPC"` to `agentMinus`, and `"ProcSubset"` to `cadvisor`, `agentMinus`, `gpuMinus`, `servarrMinus`, `nodeMinus`, and `loki`.
- [ ] `(AI)` Update unit `removeAttrs systemdHardening` calls so `hardening-baseline` has zero stale `minus` keys: drop `"ProcSubset"` in `modules/services/monitoring/{workload-metrics,loki}.nix`, `modules/services/ai/{llama-cpp,sd-cpp,sillytavern/default}.nix`, `packages/arr/{services,reconcile,seerr}.nix`, and drop `"ProcSubset"` + `"RemoveIPC"` (updating the stale `(no SystemCallErrorNumber)` comments) in `modules/services/{opencode,dsh/default}.nix`.
- [ ] `(AI)` Remove now-redundant per-unit declarations (`SystemCallErrorNumber = "EPERM"` in `docs/service.nix`, `AmbientCapabilities = ""` in `hosts/yirukou/goaccess.nix`, `RemoveIPC = true` in `packages/arr/services.nix`), replace `testHardening` in `packages/arr/test.nix` with `(import ../../modules/hardening.nix).baseline`, and verify `vector`'s `AmbientCapabilities = lib.mkForce ""` still beats nixpkgs's default.
- [ ] `(AI)` Refactor `modules/services/monitoring/adguard-exporter/default.nix` to spread `systemdHardening`, register `prometheus-adguard-exporter = { };` under `yirukou`, and register `soularr = { };` under `yifuwuqi` in `modules/hardening.nix`.
- [ ] `(AI)` Verify: `nix fmt -- --fail-on-change`, `deadnix`/`statix`/`nixf-diagnose` on touched files, all 5 host toplevel evals, and `nix build --no-link .#checks.x86_64-linux.{contracts,gateway-failover,arr-vm}`.
- [ ] `(User)` Deploy `yirukou`, `yitaishi`, and switch `yifuwuqi`.
- [ ] `(AI)` Live-verify via `ai-ssh` (`yirukou`, `yitaishi`) and locally (`yifuwuqi`): zero failed units (`systemctl --failed`), every inventoried service `active` with `NRestarts=0`, `systemctl show -p ProcSubset,RemoveIPC,PrivateMounts,SystemCallErrorNumber,AmbientCapabilities` matching the baseline/minus spec, and `/adguard/metrics` + `prometheus-adguard-exporter` journal clean under `ProcSubset = "pid"`.

### Phase 2 — Completeness & duplicate-`BindPaths` pure-eval contracts

**Acceptance criteria**:

- Affected hosts: `yifuwuqi`, `yirukou`, `yitaishi` (completeness); all 5 hosts (duplicate `BindPaths`).
- `hardening-completeness` rejects any newly added custom long-running or timer-triggered non-`oneshot`/`dbus` unit not listed in `hardening.units.<host>` or `hardening.upstreamAllowlist.<host>`, and rejects stale allowlist entries.
- `bind-paths-unique` rejects duplicate canonical destination paths within or across `BindPaths` / `BindReadOnlyPaths` (handling both string and list values) and forbids manual `/nix/store` or `/bin/sh` binds on `confinement.enable` units.
- Controlled negative probes via `extendModules` prove both contracts fail on synthetic regressions.

Checklist:

- [ ] `(AI)` Add `upstreamAllowlist` (per-host map of upstream target units with short disposition reasons) to `modules/hardening.nix`, and add `hardeningCompleteness` + `bindPathsUnique` to `nix/checks/contracts/fleet.nix` (wired into `nix/checks/contracts/default.nix`).
- [ ] `(AI)` Prove non-vacuity and controlled negative regressions via `extendModules`: synthetic uninventoried unit fails `hardening-completeness`, synthetic stale allowlist row fails, synthetic duplicate `BindPaths`/`BindReadOnlyPaths` (including cross-option and trailing-slash collision) fails `bind-paths-unique`.
- [ ] `(AI)` Verify: `nix fmt -- --fail-on-change`, `deadnix`/`statix`/`nixf-diagnose`, and `nix build --no-link .#checks.x86_64-linux.contracts`.

### Phase 3 — Staged filesystem confinement (`systemd.services.<name>.confinement`)

#### Phase 3a — Nginx confinement (`yirukou` edge + `yifuwuqi` local ingress)

**Acceptance criteria**:

- Affected hosts: `yirukou` (`edge`), `yifuwuqi` (`local`).
- Both `nginx.service` instances run inside `/run/confinement/nginx.service` with only the nginx + `/nix/store/...-nginx.conf` store closure (including `mapleMono` fonts on `yifuwuqi`) plus explicit binds verified from rendered `nginx.conf`:
  - Shared `/etc` binds (ro): `/etc/passwd`, `/etc/group`, `/etc/nsswitch.conf`, `/etc/resolv.conf`, `/etc/hosts`, `/etc/ssl/certs`.
  - Shared mTLS bind (when `yi.mtls.enable`): `/persist/keys/mtls` (ro).
  - `yirukou` (`edge`): `/var/lib/acme/aset.love` (ro — narrower than `/var/lib/acme`, keeping `.lego`/`.minica` outside the chroot; verify no external symlinks), `/var/lib/goaccess` (ro), auto-mounted `LogsDirectory = "nginx"` (so `goaccess` keeps reading `/var/log/nginx/access.log`), and `PrivateUsers` + ports `80`/`443` mechanism per Open Question #1.
  - `yifuwuqi` (`local`): `/run/grafana` (**rw `BindPaths`**, required for `connect(2)` on `grafana.sock`), `/run/opencode-ingress-credential` (ro), `/run/dsh-ingress-credential` (ro), and `PrivateUsers = lib.mkForce "identity"` (preserving `SupplementaryGroups = [ "mtls" ]` and `grafana.sock` `nginx` GID while isolating host-userns capabilities; verified in VM test).
- `dr-recovery` VM test (HTTP-only `yifuwuqi` local ingress) stays green.
- Dedicated `nginx-confinement` VM test passes: serves HTTPS/mTLS, reloads cleanly (`systemctl reload nginx` and `nginx-config-reload.service`), and cannot read `/persist/keys/sops` or unmounted `/nix/store` paths from the nginx worker namespace.

Checklist:

- [ ] `(AI)` Confirm Open Question #1 (`PrivateUsers` on `yirukou`), verify `/var/lib/acme/aset.love` has no symlinks outside that directory, and confirm whether any runtime `/etc` or dynamic loader files are missing under chroot.
- [ ] `(AI)` Enable `confinement` for `nginx.service` in `modules/services/nginx/{default,edge,local-ingress}.nix` (share common `/etc` + mTLS bind wiring in `default.nix` without premature abstraction).
- [ ] `(AI)` Write and run a `pkgs.testers.runNixOSTest` check (`nginx-confinement`) exercising edge + local roles, reload, and negative chroot-escape assertions; verify `dr-recovery` and `contracts` (`bind-paths-unique`, `hardening-completeness`) stay green.
- [ ] `(User)` Deploy `yirukou` first (rollback-safe via `deploy .#yirukou`), then switch `yifuwuqi`.
- [ ] `(AI)` Live-verify edge vhosts (`aset.love`, gated vhost Authelia redirect, DoH `:3443`, `goaccess.aset.love`), `yifuwuqi:24120` mTLS + Grafana socket + OpenCode/DSH credential includes + SillyTavern `/theme-fonts/`, Prometheus scrapes, Vector Loki shipping, and `systemctl show -p RootDirectory,PrivateUsers nginx` on both hosts.

#### Phase 3b — Staged confinement for `yifuwuqi` / `yirukou` custom & exposed services

**Acceptance criteria**:

- Evaluate and confine high-value isolated units one wave at a time (starting with small stateless/loopback units like `docs`, `prometheus-adguard-exporter`, then `sillytavern` / `loki` / `vector`), recording explicit `confine = false` reasons for poor candidates (`podman`, GPU units, `opencode`/`dsh`, `cadvisor`, `smartd`, `wan-monitor`).

Checklist:

- [ ] `(AI)` Inventory confinement candidates and non-candidates across `modules/hardening.nix`, starting with `docs` and `prometheus-adguard-exporter`, with VM or sandbox verification per wave.
- [ ] `(User)` Deploy each verified wave independently.
- [ ] `(AI)` Live-verify every confined unit, update `docs/src/services/dns-and-proxy.md` / host docs as needed, and retire this plan in the completing change set.

## Rollout order

1. **Phase 1 (baseline + `prometheus-adguard-exporter` + `soularr`)** — independent release; zero chroot risk; VM-tested via `gateway-failover` and `arr-vm`, then live-verified across `yirukou`, `yitaishi`, and `yifuwuqi`.
1. **Phase 2 (completeness + duplicate-`BindPaths` contracts)** — pure-eval CI/contract lock; can land with Phase 1 or immediately after.
1. **Phase 3a (VM-tested nginx confinement)** — isolated release (`yirukou` first with magic rollback, then `yifuwuqi`) after the VM test passes.
1. **Phase 3b (remaining confinement waves + retirement)** — incremental waves per service group, retiring this plan once complete.

## Open questions

1. **Phase 3a `yirukou` nginx `PrivateUsers` + ports `80`/`443`** (`PrivateUsers = true` breaks `SupplementaryGroups = [ "mtls" ]` on both hosts): use `PrivateUsers = lib.mkForce false` on `yirukou` nginx (keeps `CAP_NET_BIND_SERVICE` and `mtls` group without changing global sysctl), or set `PrivateUsers = lib.mkForce "identity"` + `net.ipv4.ip_unprivileged_port_start = 80` on `yirukou` (keeps host-userns capability isolation and `mtls` group while lowering the unprivileged port floor to 80)?
1. **Phase 3b scope**: after nginx (Phase 3a), confine only the highest-value exposed/custom units (`docs`, `sillytavern`, `prometheus-adguard-exporter`, `goaccess`, `loki`, `vector`), or also wrap upstream-managed units (`adguardhome`, `unbound`, `authelia`, `forgejo`, `grafana`)?
