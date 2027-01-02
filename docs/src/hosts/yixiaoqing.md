# Host Profile: yixiaoqing (Mobile Laptop)

`yixiaoqing` is the mobile laptop workstation, designed for battery efficiency, secure roaming, hardware biometric authentication, and scrollable Wayland tiling.

______________________________________________________________________

## 1. System & Hardware Specifications

| Component               | Specification                                                                               |
| ----------------------- | ------------------------------------------------------------------------------------------- |
| **Role**                | Mobile Workstation, Portable Development Client                                             |
| **Architecture**        | `x86_64-linux` (Lenovo ThinkPad X1 Carbon Gen 13, Intel Core Ultra 7 266V Lunar Lake)       |
| **GPU / Display**       | Intel Arc Xe2 (`xe` driver), 2.8K OLED Display (2880x1800 @ 60Hz, 1.5x scale)               |
| **Kernel & Boot**       | Linux kernel with `xe` PSR2/Panel Replay, FBC, SAGV & DC5/DC6; systemd-boot (limit 10)      |
| **Filesystems**         | Ext4 root (`8e1677d4-bc8f-4aa0-ba94-4a52aeead21e`), VFAT `/boot` (`3412-16F4`)              |
| **Swap & Memory**       | `zstd` zramSwap (100%, priority 100) + NVMe swap (`287e3d76-e122-4a82-bb39-ca2f5c42cc41`)   |
| **Power Strategy**      | TLP `power-saver` (`SAV`) on battery, Lenovo DYTC `low-power` EC, S0ix `s2idle` + OLED DPMS |
| **Secrets Integration** | Sops-nix with post-quantum age key (`/persist/keys/sops/age-pq.key`)                        |

______________________________________________________________________

## 2. Power Management & Thermal Tuning

```text
┌─────────────────────────────────────────────────────────────┐
│                    yixiaoqing Power Plan                    │
├──────────────────────────────┬──────────────────────────────┤
│ AC Power (PRF)               │ Governor: performance        │
│                              │ EPP: performance             │
│                              │ CPU Max: 100%, Boost: ON     │
├──────────────────────────────┼──────────────────────────────┤
│ Battery Power (SAV default)  │ Governor: powersave          │
│                              │ EPP: power                   │
│                              │ CPU Max: 35%, Boost: OFF     │
│                              │ Platform: low-power          │
├──────────────────────────────┼──────────────────────────────┤
│ Battery Health Care          │ Start Charge: 75%            │
│                              │ Stop Charge: 80%             │
├──────────────────────────────┼──────────────────────────────┤
│ Idle & Sleep                 │ 3m OLED DPMS, 5m Lock,       │
│                              │ 10m / Lid S0ix (s2idle)      │
└──────────────────────────────┴──────────────────────────────┘
```

Configured via `modules/desktop/tlp.nix`, `hosts/yixiaoqing/power.nix`, and `hosts/yixiaoqing/services.nix`:

- **TLP 1.10 Power Profiles (`PRF` / `BAL` / `SAV`)**:
  - **Battery Health**: Enforces charge thresholds (`START_CHARGE_THRESH_BAT0 = 75`, `STOP_CHARGE_THRESH_BAT0 = 80`) to extend battery lifespan.
  - **On AC (`PRF`)**: Governor `performance`, EPP `performance`, full boost enabled, PCIe ASPM `performance`, Xe2 GPU `base`.
  - **On Battery (`SAV` default via `TLP_PROFILE_BAT = "SAV"`)**: Publishes `ActiveProfile = "power-saver"` over `tlp-pd` (`org.freedesktop.UPower.PowerProfiles`) so browsers, Electron, and GLib apps throttle background timers; sets governor `powersave`, EPP `power`, `max_perf_pct = 35%`, boost off, `platform_profile = low-power`, PCIe ASPM `powersupersave`, Xe2 GPU `power_saving`, runtime PM `auto`, `MAX_LOST_WORK_SECS_ON_BAT = 60`, sound power save, and rfkill-blocks unused `bluetooth`/`nfc`/`wwan` radios so `btintel_pcie` leaves `D0`.
- **Xe2 Graphics & Shell-Agnostic Power Sync (`dms` + `noctalia`)**:
  - Lunar Lake's `xe` driver runs per-chip GuC SLPC, DMC (`xe2lpd_dmc`), PSR2/Panel Replay, FBC, SAGV, and DC5/DC6 with the kernel's 100 ms NVMe APST latency budget.
  - `yixiaoqing-power-sync` (`systemd.user.services` + `inotify` `PathChanged = "/run/tlp/last_pwr"` and Noctalia `[hooks]`) works identically under both **DMS** and **Noctalia**: when unplugged or in `power-saver`, it disables Umbriel blur, shadows, and animations, turns off `tpacpi::kbd_backlight`, and soft-blocks unconnected Bluetooth (`btintel_pcie`), restoring compositor visuals on AC.
  - `yixiaoqing-bt-rfkill` watches `org.bluez.Adapter1` over D-Bus and runs `rfkill block bluetooth` whenever Bluetooth is powered off from either DMS or Noctalia.
  - Both shells enforce matching battery idle schedules (`3m` OLED DPMS, `30s` locked DPMS, `5m` lock, `10m` S0ix suspend) and disable audio spectrum visualizers, title marquees, and screen-time/wellbeing disk writes; Noctalia relaxes `system.monitor` polling (`15s` CPU/RAM/net, `60s` disk) and DMS `DgopService` switches to its `6s` `power-saver` cadence.
- **Idle, Sleep & Firmware Thermals**:
  - Lid close enters native S0ix `s2idle` directly; Lenovo's hardware DYTC controller and `proc_thermal_pci` manage Lunar Lake thermals passively without `thinkfan` EC polling or `thermald`.
- **On-Demand Daemons & Mounts**:
  - `docker.service` is socket-activated (`virtualisation.docker.enableOnBoot = false`), `printing` (`cups`) stays disabled across shells, and Valent's XDG autostart is suppressed on login.
  - NFSv4.2 automounts unmount after 5m idle (`x-systemd.idle-timeout=5min`) with `nfs-mounts-recover.timer` relaxed to 5m (`AccuracySec = 2min`).

______________________________________________________________________

## 3. Desktop Shell & HiDPI Configuration

- **Compositor & Shell**: Umbriel Wayland scrolling-tiling compositor (`inputs.umbriel`) paired with Noctalia desktop shell (`inputs.noctalia`).
- **tuigreet**: Clean, lightweight TUI login manager powered by `greetd`.
- **HiDPI Scaling**: 2880x1800 display rendered at **1.5 fractional scaling** (`QT_QPA_PLATFORM = "wayland"`, `NIXOS_OZONE_WL = "1"`).
- **Stylix & Yimoka Theming**: Unified `yimoka` dark theme across Noctalia, Umbriel, GTK, Qt, and terminal utilities.
- **Lan Mouse KVM**: Seamlessly bridges mouse cursor across left screen boundary onto desktop `yitaishi`.

______________________________________________________________________

## 4. Multi-Layered Authentication & Security

```text
┌─────────────────────────────────────────────────────────────┐
│                 yixiaoqing Auth Mechanisms                  │
├──────────────────────────────┬──────────────────────────────┤
│ 1. Fingerprint (fprintd)     │ Biometric PAM auth for login │
│                              │ and Polkit                   │
├──────────────────────────────┼──────────────────────────────┤
│ 2. TPM2-FIDO2 Virtual Token  │ Optional (disabled by        │
│                              │ default for Chrome QR keys)  │
├──────────────────────────────┼──────────────────────────────┤
│ 3. Post-Quantum Age Key      │ Decrypts Sops secrets        │
└──────────────────────────────┴──────────────────────────────┘
```

- **Fingerprint PAM Auth**: `services.fprintd.enable = true` provides fast biometric unlock.
- **TPM2 Virtual FIDO2 Token**: Available via `modules/services/identity/tpm-fido2.nix`, disabled by default so Chrome defaults to QR-code (caBLE/hybrid) passkeys (`tpm-fido` returns `CTAP2_ERR_NO_CREDENTIALS` without user presence, preempting Chrome's QR flow).

______________________________________________________________________

## 5. Networking & Roaming Mesh

- **NetworkManager**: Handles Wi-Fi roaming with power savings enabled (`wifi.powersave = true`).
- **Tailscale with Full Traffic Tunneling**:
  - IP: `100.69.0.3/32`.
  - Configured with `exitNodeHost = "100.69.0.1"` (routes all roaming internet traffic securely through `yirukou`).
  - Tailscale SSH enabled for remote administration.
- **NFSv4.2 Client Automounts**:
  - Mounts `/mnt/nfs/share` and `/mnt/nfs/the.files` from `100.69.0.6` over Tailscale (`wg-v1-ts-pqh-v1`), monitored by `nfs-mounts-recover.timer`.
- **Distributed Build Client**:
  - Offloads heavy compilation jobs to `yifuwuqi` (16 jobs) and `yitaishi` (16 jobs), keeping laptop fans silent.

______________________________________________________________________

## 6. Key Source Files

- `hosts/yixiaoqing/configuration.nix`
- `hosts/yixiaoqing/hardware.nix`
- `hosts/yixiaoqing/boot.nix`
- `hosts/yixiaoqing/power.nix`
- `hosts/yixiaoqing/networking.nix`
- `hosts/yixiaoqing/services.nix`
- `modules/desktop/umbriel.nix`
- `modules/desktop/noctalia.nix`
- `modules/desktop/scrolling.nix`
- `modules/desktop/keybinds/umbriel.nix`
- `users/programs/umbriel.nix`
- `users/programs/noctalia/default.nix`
- `users/programs/noctalia/config.toml`
- `modules/desktop/greetd.nix`
- `modules/desktop/tlp.nix`
- `modules/services/identity/tpm-fido2.nix`
