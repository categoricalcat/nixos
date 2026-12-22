# yifuwuqi OOM protection

Status: Live on `yifuwuqi` 2026-12-21 after deploy of `6c1b021`. Caps and oomd kill match the plan. Next Hydra eval and agent session not yet observed.

## Objective

Stop `yifuwuqi` from livelocking or unclean-rebooting when Hydra/nix eval or agents exhaust RAM and zram. Prefer killing the offender over host death. Keep PostgreSQL, llama.cpp, and other core services safer than eval/agents.

## Current state

- Host `yifuwuqi`: 19.3 GiB Linux-visible RAM, zram-only swap, `vm.swappiness=180`.
- Unclean reboot 2026-12-21 16:35 -03 after MemAvailable and SwapFree hit 0. journald memory pressure 117 times from 16:22. No user-readable kernel OOM victim. `node_vmstat_oom_kill` stayed 0.
- `systemd-oomd` is enabled (NixOS default) but `/etc/systemd/oomd.conf` is empty. `system.slice` / `user.slice` / `machine.slice` have `MemoryMax=infinity`. `ManagedOOMMemoryPressure=auto` (kill not enabled). `earlyoom` is absent.
- Only `hydra-evaluator` has `MemoryHigh=10G` `MemoryMax=12G`. After reboot `hydra-evaluator` `MemoryPeak` ~9.3 GiB.
- Prometheus: 16:11 nix RSS 9294 MiB, MemAvailable 76 MiB. Hydra `nixos:develop` eval started 16:16; `nix-eval-jobs` RSS 8703 MiB at 16:20; at 16:21:45 RAM and swap 0. Agents present (`MainThread` ~1.6-2.1 GiB, cursor/grok ~1.7 GiB) but not the multi-GiB spike of this crash. User reports agents frequently kill `yifuwuqi`.
- Repo gaps before this change: no `ManagedOOMMemoryPressure=kill`, `nix-daemon` `max-jobs=16` uncapped, `forgejo-runner` capacity 8 uncapped, opencode/dsh/user agents uncapped. `nix.settings.cores=4` and CPU/IOWeight 50 already on `nix-daemon` and `forgejo-runner`.
- Minecraft is not a NixOS unit in this flake (sibling `mc-aset-loveland`). Root-slice oomd covers `machine.slice` if a container is the offender.

## Decisions

- Enable `systemd.oomd.enableRootSlice`, `enableSystemSlice`, and `enableUserSlices` so `ManagedOOMMemoryPressure=kill` lands on `-.slice`, `system.slice`, and `user.slice`. Root slice is required to watch `machine.slice`. Do not set `ManagedOOMSwap=kill`: zram with swappiness 180 makes swap occupancy normal.
- Override nixpkgs `ManagedOOMMemoryPressureLimit` `mkDefault "80%"` to `"60%"`, matching systemd `DefaultMemoryPressureLimit` default and the nixpkgs oomd example. 80% is late relative to the 16:22-16:35 livelock.
- Keep `hydra-evaluator` `MemoryHigh=10G` `MemoryMax=12G`. Do not loosen. Gang eval needs `2 * 4608 MiB`.
- Cap `nix-daemon` at `MemoryHigh=6G` `MemoryMax=8G` so local builds (Hydra's local builder, runner jobs) cannot take the host. The 9294 MiB `nix` RSS was the client CLI (process-exporter groups by comm, `modules/addresses/monitoring.nix`), which evaluates in its caller's cgroup: `user.slice` oomd and the agent/runner caps cover it, not this cap. Concurrent 8G daemon + 12G evaluator still exceeds 19.3 GiB; oomd is the backstop.
- Cap `opencode` and `dsh` at `MemoryHigh=3G` `MemoryMax=4G` (above observed ~2.1 GiB). Do not invent a Cursor systemd unit; `user.slice` oomd covers interactive agents.
- Cap `forgejo-runner-yifuwuqi` at 4G/6G. Nix work it submits still counts against `nix-daemon`. The `github-runner-nixos` cap left with that runner (2026-12-22).
- Set `ManagedOOMPreference=avoid` on `postgresql` and `llama-cpp` on this host only. Leave `llama-cpp.nix` unchanged because `yitaishi` imports it. `hydra-queue-runner` and `hydra-builder` already set `avoid` in nixpkgs.
- Do not change zram size, do not disable Hydra, do not add flake-level contracts for this plan. No extra module assertions either: they would restate values defined once in `hosts/yifuwuqi/oom.nix`, and `modules/services/ci/hydra/coordinator.nix` already asserts evaluator `MemoryMax=12G`.
- Every new setting lives in host-only `hosts/yifuwuqi/oom.nix` as unit overrides; shared modules stay unchanged. Omit restated defaults: `systemd.oomd.enable` (NixOS default `true`) and oomd.conf `DefaultMemoryPressureLimit=60%` / `DefaultMemoryPressureDurationSec=30s` (systemd 262 `oomd.conf(5)`; live `oomctl` reports both).

## Phases

### 1. Record evidence and option names

- [x] `(AI)` Confirm host `yifuwuqi`, empty `/etc/systemd/oomd.conf`, and current git dirt from concurrent work.
- [x] `(AI)` Verify oomd and slice option names in `/etc/nix/inputs/nixpkgs/nixos/modules/system/boot/systemd/oomd.nix`, `nixos/lib/systemd-unit-options.nix`, and systemd 262 `oomd.conf(5)` / `systemd.resource-control(5)`.

### 2. Declare kill policy and caps

- [x] `(AI)` Write this plan.
- [x] `(AI)` Put the policy in `hosts/yifuwuqi/oom.nix`, imported by `configuration.nix`: oomd kill on root/system/user slices at 60%, caps on `nix-daemon`, `opencode`, `dsh`, `forgejo-runner-yifuwuqi`, and `github-runner-nixos`, and `ManagedOOMPreference=avoid` on `postgresql` and `llama-cpp`.
- [x] `(AI)` Keep `hydra-evaluator` 10G/12G in `modules/services/ci/hydra/coordinator.nix`.
- [x] `(AI)` Document the policy in `docs/src/hosts/yifuwuqi.md`.

### 3. Verify checkout

- [x] `(AI)` Format/lint touched files (`nixfmt --check`, `statix check`, `deadnix --fail`, `nixf-diagnose`; Markdown through `treefmt --stdin`).
- [x] `(AI)` Eval `.#nixosConfigurations.yifuwuqi.config.system.build.toplevel.drvPath`. Done 2026-12-21 in a `MemoryMax=7G` `MemorySwapMax=0` user scope (peak 2.9 GiB, ~22 s). The drvPath follows every tracked edit through the `self` registry pin; with that pin removed, `nix-diff` of HEAD plus `oom.nix` against the worktree differs only in the `docs/build.sh` comment inside `build-gang-docs`. Rendered units: `-`/`system`/`user` slices `ManagedOOMMemoryPressure=kill` at 60%; the caps above; `avoid` on `postgresql`, `llama-cpp`, `hydra-queue-runner`; `oomd.conf` empty. `nix flake check` was not run.

### 4. Activate

- [x] `(User)` Rebuild `yifuwuqi`: `su -` then `nh os switch /home/yi/the.files/nixos`. Confirm `oomctl`, `systemctl show -p ManagedOOMMemoryPressure,ManagedOOMMemoryPressureLimit -- -.slice system.slice user.slice`, and `MemoryMax` on `nix-daemon`, `hydra-evaluator`, `opencode`, `dsh`, `forgejo-runner-yifuwuqi`, `github-runner-nixos`. Done 2026-12-21: `develop` and `origin/develop` are `6c1b021`; `/run/current-system` deriver matches `nix eval` of this checkout. `oomctl` Dry Run no, default pressure 60%/30s. `-.slice`, `system.slice`, and `user.slice` report `ManagedOOMMemoryPressure=kill`. Live caps: `nix-daemon` 6G/8G, `hydra-evaluator` 10G/12G, `opencode` and `dsh` 3G/4G, `forgejo-runner-yifuwuqi` 4G/6G, `github-runner-nixos` 3G/4G. `postgresql` and `llama-cpp` `ManagedOOMPreference=avoid`. Per-user slices under `user@1000` still show the nixpkgs 80% drop-in.

## Rollout order

1. Land the checkout changes unstaged.
1. User rebuilds `yifuwuqi`.
1. Observe `oomctl`, `systemctl show` memory limits, and the next Hydra eval / agent session.
1. Raise a cap only with measured RSS evidence that a legitimate job was killed.

## Open questions

- Whether `nix-daemon` `MemoryMax=8G` is high enough for `max-jobs=16` local builds (NixOS VM tests, Hydra's local builder).
- Whether capped units also need `MemorySwapMax` so `MemoryMax` kills instead of swapping into zram.
- Whether Minecraft currently runs in `machine.slice` on this host; root-slice oomd is the cover if it does.
- Whether interactive Cursor/Grok sessions need a tighter `user.slice` `MemoryMax` after observing post-rebuild RSS.
