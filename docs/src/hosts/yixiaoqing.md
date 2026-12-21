# Host Profile: yixiaoqing (Mobile Laptop)

`yixiaoqing` is the mobile laptop workstation, designed for battery efficiency, secure roaming, hardware biometric authentication, and scrollable Wayland tiling.

______________________________________________________________________

## 1. System & Hardware Specifications

| Component               | Specification                                                                     |
| ----------------------- | --------------------------------------------------------------------------------- |
| **Role**                | Mobile Workstation, Portable Development Client                                   |
| **Architecture**        | `x86_64-linux` (Intel ThinkPad Platform)                                          |
| **GPU / Display**       | Intel Iris Xe Graphics, 2.8K OLED Display (2880x1800 @ 60Hz, 1.5x scale)          |
| **Kernel & Boot**       | Linux kernel with Intel GuC/FBC/PSR tuning; systemd-boot (limit 10)               |
| **Filesystems**         | Ext4 root (`8e1677d4-bc8f-4aa0-ba94-4a52aeead21e`), VFAT `/boot` (`3412-16F4`)    |
| **Swap & Hibernate**    | Dedicated Swap partition (`287e3d76-e122-4a82-bb39-ca2f5c42cc41`) for hibernation |
| **Power Strategy**      | TLP battery optimization, Thinkfan ACPI fan curve, Suspend-then-Hibernate         |
| **Secrets Integration** | Sops-nix with post-quantum age key (`/persist/keys/sops/age-pq.key`)              |

______________________________________________________________________

## 2. Power Management & Thermal Tuning

```text
┌─────────────────────────────────────────────────────────────┐
│                    yixiaoqing Power Plan                    │
├──────────────────────────────┬──────────────────────────────┤
│ AC Power                     │ Governor: performance        │
│                              │ EPP: performance             │
│                              │ CPU Max: 100%, Boost: ON     │
├──────────────────────────────┼──────────────────────────────┤
│ Battery Power                │ Governor: powersave          │
│                              │ EPP: power                   │
│                              │ CPU Max: 40%, Boost: OFF     │
├──────────────────────────────┼──────────────────────────────┤
│ Battery Health Care          │ Start Charge: 75%            │
│                              │ Stop Charge: 80%             │
├──────────────────────────────┼──────────────────────────────┤
│ Sleep & Hibernation          │ Suspend-then-Hibernate       │
│                              │ (1 hr S3 Deep Sleep -> Swap) │
└──────────────────────────────┴──────────────────────────────┘
```

Configured via `modules/desktop/tlp.nix` and `hosts/yixiaoqing/power.nix`:

- **TLP Power Profiles**:
  - **Battery Health**: Enforces charge thresholds (`START_CHARGE_THRESH_BAT0 = 75`, `STOP_CHARGE_THRESH_BAT0 = 80`) to extend battery lifespan.
  - **On AC**: Governor `performance`, EPP `performance`, full boost enabled, ASPM performance.
  - **On Battery**: Governor `powersave`, EPP `power`, frequency capped at 40%, boost disabled, PCIe ASPM `powersupersave`, sound power save enabled.
- **Intel i915 Kernel Optimizations**:
  - `i915.enable_guc=3`: Enables hardware GuC firmware submission and power management.
  - `i915.enable_psr=1`: Panel Self Refresh active to save power during static screen rendering.
  - `i915.enable_fbc=1`: Frame Buffer Compression active.
- **Sleep & Hibernation Pipeline**:
  - Kernel parameters: `mem_sleep_default=deep` (forces true S3 deep sleep), `acpi_osi="Windows 2020"`.
  - Logind: `HandleLidSwitch = "suspend-then-hibernate"` with `HibernateDelaySec = 3600` (suspends in low-power S3 for 60 minutes, then safely writes RAM state to swap and powers off).
- **Thermal & Scheduling Daemons**:
  - `thinkfan`: Direct ACPI fan control curve (`options thinkpad_acpi fan_control=1`).
  - `thermald`: Intel thermal throttling daemon.
  - `system76-scheduler`: Automatic CFS scheduling optimization for interactive desktop responsiveness.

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
