# Reaper recording hitch

Status: Not started. PipeWire clocks stay at 48 kHz / quantum 128.

## Objective

Stop the small recording hitch in Reaper on `yitaishi` by booting a kernel whose preempt choice is only `PREEMPT_RT`. Do not change the PipeWire clock rate or quantum.

## Current state

`yitaishi` used to boot zen: full `PREEMPT`, `PREEMPT_LAZY` off, 1000 Hz (`pkgs/os-specific/linux/kernel/zen-kernels.nix` in nixpkgs). Zen 7.3.4 panics before journald on this host, so [hosts/yitaishi/boot.nix](../../../hosts/yitaishi/boot.nix) sets `musnix.kernel.packages = pkgs.linuxPackages_latest`.

Nixpkgs sets that kernel to lazy preempt (`common-config.nix`, `PREEMPT = no`, `PREEMPT_LAZY = yes` on 6.18+). Lazy preempt is the small stall while recording (UI and disk threads). A stock 7.3 kernel on this fleet prints `PREEMPT_DYNAMIC` in `/proc/version` (seen on `yifuwuqi`). Zen would print `PREEMPT`. Realtime would print `PREEMPT_RT`. The live `yitaishi` string has not been read yet.

`musnix.kernel.realtime = true` in [modules/audio/default.nix](../../../modules/audio/default.nix) is supposed to rebuild that kernel with `PREEMPT_RT`. It does not clear `PREEMPT_LAZY`. Both symbols end up `y`. nixpkgs `generate-config.pl` dies with `conflicting answers!` on that choice, and `ignoreConfigErrors` does not catch that die. A successful switch therefore stays on the vanilla lazy kernel. Zen stays out.

The same audio module pins `default.clock.rate` 48000 and quantum 128 (min = max = 128). A Scarlett + Reaper measurement at that setting was 7 xruns / 60 s. That floor stays. This plan does not buy fewer xruns by raising the buffer.

## Decisions

- The only code change is the kernel preempt choice on `yitaishi`. `services.pipewire` is untouched. Rate stays 48000. Quantum stays 128.
- In [hosts/yitaishi/boot.nix](../../../hosts/yitaishi/boot.nix), `lib.mkForce` `boot.kernelPackages` to `linuxPackagesFor` of `linuxPackages_latest.kernel.override` with one yes in the preempt choice: `EXPERT = yes`, `PREEMPT_RT = mkForce yes`, `PREEMPT` / `PREEMPT_LAZY` / `PREEMPT_VOLUNTARY` = `mkForce no`, `RT_GROUP_SCHED = no`.
- `mkForce` on `boot.kernelPackages` is required. musnix also assigns that option, and its `kernel.override` replaces `structuredExtraConfig` wholesale, so a `PREEMPT_LAZY = no` placed on `musnix.kernel.packages` would be dropped. Keep `musnix.kernel.packages = pkgs.linuxPackages_latest` so the zen comment still names the base package.
- One line in [docs/src/hosts/yitaishi.md](../hosts/yitaishi.md): the booted kernel is that package rebuilt with `PREEMPT_RT`.
- If `/proc/version` on `yitaishi` already contains `PREEMPT_RT`, stop. Do not edit the kernel and do not touch clocks.

## Phases

### 1. Confirm the booted kernel

- [ ] (AI) `ai-ssh yitaishi cat /proc/version`. If the line contains `PREEMPT_RT`, stop this plan. Clocks stay.

### 2. Force the preempt choice

- [ ] (AI) Apply the `mkForce` kernel in `hosts/yitaishi/boot.nix` and the one-line doc update. Eval the merged structured config and show `PREEMPT_RT` y and `PREEMPT_LAZY` n. `nix fmt`, `deadnix`, and `statix` on the touched Nix file. The diff must not touch `services.pipewire`.

### 3. Boot it

- [ ] (User) Rebuild and reboot `yitaishi`. Kernel build and activation stay with the user. After reboot, `cat /proc/version` must contain `PREEMPT_RT`.
- [ ] (User) Record the same passage at 48 kHz / quantum 128. Note the Reaper Performance Meter xrun count over 60 s. Clocks stay 128. The count is the result, not a prompt to change the buffer.

## Rollout order

Confirm the live version string, then the kernel config, then the user rebuild and reboot, then one recording at the existing clocks. No PipeWire change before or after the reboot.

## Open questions

- None. If the hitch remains on `PREEMPT_RT` at quantum 128, that is the measured floor. A later plan would have to say so; this one does not raise the quantum.
