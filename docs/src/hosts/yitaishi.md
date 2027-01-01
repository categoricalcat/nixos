# Host Profile: yitaishi (Workstation & Studio)

`yitaishi` is the primary desktop workstation, remote Nix build node, real-time pro-audio studio (DAW), and gaming/racing simulation rig.

______________________________________________________________________

## 1. System & Hardware Specifications

| Component               | Specification                                                                                                                |
| ----------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| **Role**                | Workstation, Remote Nix Builder, Audio Studio, Sim Racing, VR                                                                |
| **Architecture**        | `x86_64-linux` (AMD Ryzen CPU + AMD Radeon RX 7900 XTX)                                                                      |
| **GPU / Acceleration**  | AMD Radeon RX 7900 XTX (24 GB VRAM, gfx1100, ROCm / HIP enabled)                                                             |
| **Kernel & Boot**       | `linuxPackages_latest` kernel rebuilt with `PREEMPT_RT` (musnix), Lanzaboote UEFI Secure Boot (`sbctl`)                      |
| **Filesystems**         | Btrfs root (`2e6f5a45-d509-48fb-ac15-47788d92fd95`) with `@` and `@home` subvolumes                                          |
| **Mounted Drives**      | `/mnt/slowass` (XFS), `/mnt/jooj` (XFS), `/mnt/windows` (`ntfs-3g` automount)                                                |
| **Swap & Memory**       | 32 GiB DDR5 (2×16 GiB, 5600 MT/s); ~51.6 GiB NVMe swap partition (`pri=20`) + 30 GiB `/var/lib/swapfile` (`pri=10`), no zram |
| **Power Profile**       | Ultra-performance zero-power-saving policy (`tuned`, ASPM off, boost locked)                                                 |
| **Secrets Integration** | Sops-nix with PQ age identity (`/persist/keys/sops/age-pq.key`)                                                              |

______________________________________________________________________

## 2. Power Management & Hardware Tuning

Workstation `yitaishi` is configured for raw throughput, zero latency spikes, and predictable real-time execution:

- **Tuned Daemon (`tuned`)**: Enforces `yitaishi-performance` profile inheriting `latency-performance`.
- **Aggressive Kernel Parameters**:
  - `pcie_aspm=off`, `pcie_port_pm=off`, `usbcore.autosuspend=-1`
  - `nvme_core.default_ps_max_latency_us=0` (zero NVMe power-state sleep latency)
  - `snd_hda_intel.power_save=0`, `amdgpu.runpm=0` (disables GPU runtime power management)
- **Runtime Performance Lock (`yitaishi-no-power-saving.service`)**:
  - Executed on boot and upon any resume event.
  - Locks CPU energy performance preference (`EPP`) to `performance`.
  - Forces CPU core boost (`cpb_boost = 1`) and AMD P-State active mode.
  - Forces AMD GPU DPM performance level to `high`.
- **GPU Overclocking / Overdrive**: `hardware.amdgpu.ppfeaturemask = "0xffffffff"` enables full clock, voltage, and fan tuning via LACT.

______________________________________________________________________

## 3. Desktop Environment & Multi-Monitor Layout

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                          Triple Monitor Topology                            │
├──────────────────────────┬──────────────────────────┬───────────────────────┤
│ Left Display             │ Center Display (Primary) │ Right Display         │
│ 2560x1080 @ 75Hz         │ 3840x2160 @ 120Hz        │ 1920x1080 @ 240Hz     │
│ Ultra-wide Work / Code   │ 4K High-Refresh Gaming   │ E-Sports / Monitoring │
└──────────────────────────┴──────────────────────────┴───────────────────────┘
```

- **Compositor & Shell**: Umbriel Wayland scrolling-tiling compositor (`inputs.umbriel`) paired with DankMaterialShell (`inputs.dms`); `host.barScreenPreferences = [ "DP-1" ]` puts the bar, DMS overlays (notifications, OSD, lock screen), and Umbriel `general.xwayland_primary_output` on the ultrawide (`DP-1`) so X11/Wine games see `2560x1080` modes instead of the 4K TV as XRandR primary.
- **tuigreet**: Clean, lightweight TUI login manager powered by greetd; boots straight into Umbriel as `yi` (`desktop.autologinUser`).
- **Stylix Theming**: Dark polarity base16 theme (`theme.nix`), custom fonts and cursors (`theme-assets.nix`), GTK/Qt/GRUB/Plymouth targets enabled.
- **Lan Mouse KVM**: Software KVM configured to seamlessly move cursor across the right screen boundary onto laptop `yixiaoqing`.
- **FIDO2 Authentication**: PAM U2F authentication enabled for system login (`sudo` is disabled gang-wide; local root elevation uses `su -` with the SOPS `passwords/root` entry).

______________________________________________________________________

## 4. Pro-Audio Production DAW Studio

Configured via `modules/audio/default.nix` (realtime, PipeWire, WirePlumber, PAM), `modules/audio/plugins.nix` (packages, custom derivations from `modules/audio/packages/`, Audio Assault data links), `modules/audio/home.nix` (yi's MIDI library and plugin folders), and `modules/audio/amplitube.nix` (Wine/yabridge/WineASIO):

### 4.1 Real-Time Kernel & Low-Latency PipeWire

- **Musnix Integration**: Real-time audio kernel privileges, thread priority tuning, `rtcqs` system diagnostic tool.
- **PipeWire Studio Tuning**:
  - Sample Rate: **48,000 Hz** (`modules/audio/default.nix`; 96 kHz remains in the allowed-rates list).
  - Quantum Buffer: **128 samples** (~2.67 ms latency at 48 kHz).
  - Realtime Kit (`rtkit`) priority boosting (from `modules/desktop.nix`).
- **Declared I/O** (`hosts/yitaishi/audio.nix` inventory, `modules/audio/io.nix` rules):
  - **Raw hardware**: Scarlett 4i4 pro-audio in/out (DAW/direct; hardware default sink), EMEET SmartCam S600 source, USB HIFI/SAVITECH duplex sink+source (bitperfect sink, priority 1500, not default), Navi 31 HDMI/DP and both HDA controllers named and held Off while they expose no nodes, USB2.0-BT dongle present with no Bluetooth audio nodes.
  - **App channels**: `scarlett_in1` (mono AUX0), `easyeffects_sink`, `easyeffects_source`. EasyEffects 8 defaults `processAllOutputs` and `processAllInputs` to true, so desktop streams move onto those virtual nodes. EasyEffects input is pinned to `scarlett_in1`; playback stays pinned to Scarlett pro-output. WirePlumber default source is `scarlett_in1`, not the 6-ch Scarlett pro-input. After rebuild, `wpctl clear-default` so a saved Scarlett `pro-input-0` selection does not override `scarlett_in1`.
  - **Raw MIDI**: WirePlumber `Midi-Bridge`; Launchkey ports keep ALSA names `Launchkey MK4 25 MIDI In` and `Launchkey MK4 25 DAW In`; Scarlett 4i4 MIDI keeps ALSA client `Scarlett 4i4 4th Gen` port `Scarlett 4i4 4th Gen MIDI 1`.

### 4.2 Production Tools & Plugin Ecosystem

- **DAWs & Audio Editors**: Reaper, Tenacity.
- **MIDI Composition & Sequencing**: LMMS, Giada, Seq66, QMidiArp, Helio Workstation, MIDIVisualizer.
- **Drum Synthesis & Samplers**: MT-PowerDrumKit 2.1.5.3 (VST3), Drum Locker 1.0.3 (VST3, LV2), Versilian Virtuosity Drums 0.925 (SFZ via `sfizz-ui` VST3/LV2 and `sfizz_jack`), DrumGizmo (CrocellKit, MuldjordKit multi-mic drumkits), AVL Drumkits, Hydrogen, Geonkick, Drumkv1.
- **Synthesizers & Processors**: Vital, Surge-XT, Helm, Odin2, Dexed, Cardinal, Stochas, Fluidsynth, LSP-Plugins suite, Calf Studio Gear, Dragonfly Reverb, Guitarix, ToneLib, Neural Amp Modeler LV2, ChowDSP.
- **Guitar Rig**: Rustortion (standalone, VST3, CLAP), Amp Locker 1.6.0 (standalone, VST3, LV2), KPP (Kapitonov Plugins Pack: tubeAmp profiler and pedals).
- **Windows Amp Compatibility**: AmpliTube 5 runs from a dedicated `yi` Wine prefix, bridges its VST3 into REAPER with yabridge, and uses WineASIO over PipeWire JACK in standalone mode.
- **MIDI Controller**: Novation Launchkey Mk4 25 — port layout, REAPER HUI control surface, firmware updates: [MIDI Controllers](../audio/midi-controllers.md). Scarlett 4i4 MIDI uses ALSA port `Scarlett 4i4 4th Gen MIDI 1` on the same page.
- **MIDI Reference Library (`~/Music/midi-library/`, read-only)**: `chords/` (ldrolez free-midi-chords), `drums-groove/` (Magenta Groove, GM-mapped), `piano-maestro/` (MAESTRO v3, CC BY-NC-SA), `songs-lakh-clean/` (Lakh `clean_midi`); `_user/` is writable for gated packs.
- **Scaffolded Preset & Library Tree (`/home/yi` only)**:
  - `~/Audio/nam/`: Neural Amp Modeler (`.nam`) profiles.
  - `~/Audio/ir/`: Speaker cabinet and room impulse responses (`.wav`).
  - `~/Audio/reaper-fxchains/`: Custom Reaper effect chain presets.
  - `~/Audio/tapf/`: KPP tubeAmp (`.tapf`) profiles; the factory profiles ship in `kpp_tubeamp.lv2/profiles/`.
  - `~/Audio/sfz/`: SFZ instrument libraries (`virtuosity-drums/` linked from the store).
  - `~/Audio Assault/PluginData/Audio Assault/AmpLockerData/`: Amp Locker factory data, linked from the store.
  - `~/Audio Assault/PluginData/Audio Assault/DrumLockerData/`: Drum Locker factory data, linked from the store.
  - `~/.vst3`, `~/.lv2`, `~/.clap`, `~/.vst`: writable directories for plugins installed outside Nix.
  - `/usr/lib/{lv2,clap}` and `/usr/local/lib/{lv2,clap}`: symlinks to the system profile. Those are REAPER's built-in LV2 and CLAP search paths.

______________________________________________________________________

## 5. Sim Racing, VR & Gaming

Configured in `hosts/yitaishi/gaming.nix` and `modules/gaming.nix`:

- **Fanatec Racing Hardware**: Kernel module and udev rules (`services.fanatec.enable = true`) for direct-drive wheelbases and pedals.
- **GameMode Integration**:
  - Automatically pauses background daemon resource contention (`coolercontrold`, `lactd`) during gaming sessions via a scoped Polkit rule (`security.polkit.extraConfig`, no `sudo`).
  - Disables GNOME Vitals extension while games are active to prevent frame drops.
- **WiVRn VR Streaming**: OpenXR / SteamVR wireless headset streaming over local network (`host.vr = true`).
- **Steam & Tools**: Steam with Proton-GE, Gamescope micro-compositor, Lutris.

______________________________________________________________________

## 6. Remote Nix Builder & Mesh AI Inference

- **High-Throughput Derivation Worker**: Configured with 16 parallel build jobs (`speedFactor = 360`).
- **Distributed Build Access**: Accepts remote build derivations from `yifuwuqi` (during CI runs) and `yixiaoqing` (laptop offload) over Tailscale on port `24212`.
- **Pinned Host Key Authentication**: Registered in `secrets/keys.nix` under `keys.hosts.yitaishi`.
- **Vulkan llama.cpp router**: `127.0.0.1:11436` and `100.69.0.4:11436` serve one model and one slot on the RX 7900 XTX (`Vulkan0`, `split-mode=none`). Idle unload is 15 minutes; the saved prompt cache is limited to 2048 MiB. The router uses the upstream `llama-cpp` flake's Vulkan package for Muse Glimmer 1.5 tool parsing. `cyrogen-vesper-31b-uncensored` uses Q4_K_M at 65,536 tokens. `qwen4-35b-a3b` is the uncensored OS-Software Heretic v3 build; it uses UD-IQ4_XS at 98,304 tokens and defaults to `xhigh`. `muse-glimmer-1.5` is the uncensored synthetic0x Heretic build; it uses Q4_K_M at 65,536 tokens, text-only, defaults to `high`, and leaves vision and DFlash-2 off. Only Qwen4's lookup table is explicitly mapped to CPU memory on demand; no expert layers are assigned to the CPU.
- **Baseline and Muse notes**: December 16–18, 2026 logs averaged 34.6 tokens/s for Cyrogen (37 generations of at least 20 tokens) and 111.2 for the previous stock Qwen4 (316 across 32k and 96k configurations). Stock Qwen4 reached 98,174 tokens on this 32 GiB host. Peak VRAM was not measured. The Heretic v3 build has not been benchmarked. Muse Glimmer 1.5 has no live `yitaishi` benchmark yet; community RX 7900 XTX numbers put Q4_K at roughly 30–40 tok/s without a drafter, with DFlash-2 optional after Vulkan correctness issues settle. See [opt-in comparisons](../services/ai-rocm.md#opt-in-comparisons).
- **Agent placement**: OpenCode and DSH run only on `yifuwuqi`; desktop clients use `https://opencode.aset.love` and `https://dsh.aset.love`.
- **Vulkan stable-diffusion.cpp server**: `sd-server` serves `noobai` (NoobAI-XL Vpred 1.0 with `sdxl_vae.safetensors`) on `100.69.0.4:11437` with its Web UI at `https://sd-cpp.aset.love`. It uses CPU-backed weights, FlashAttention and VAE tiling. The LLM router does not reserve GPU space for image requests.
- **AI Observability**: `prometheus-node-exporter` binds `100.69.0.4:9100` (`systemd` collector scoped to `aiUnits.yitaishi` via `--collector.systemd.unit-include`, plus `drm` for RX 7900 XTX load/VRAM/GTT) with a source-scoped firewall rule admitting only `yifuwuqi` (`100.69.0.6`). `vector` (`yi.mtls.enable = false`) ships only `aiUnits.yitaishi` journal entries to `yifuwuqi`'s push-only Loki tailnet proxy (`http://100.69.0.6:24101`), keeping desktop logs local and failing silently when offline.

______________________________________________________________________

## 7. Network & Storage Mounts

- **LAN & Mesh**: NetworkManager with `checkReversePath = "loose"`. Tailscale IP `100.69.0.4/32`.
- **NFSv4.2 Client Automounts** (over Tailscale `wg-v1-ts-pqh-v1`):
  - `/mnt/nfs/share` $\\to$ `100.69.0.6:/share`
  - `/mnt/nfs/the.files` $\\to$ `100.69.0.6:/the.files`
  - Monitored by `nfs-mounts-recover.timer` (30-second failed-automount recovery).

______________________________________________________________________

## 8. Key Source Files

- `hosts/yitaishi/configuration.nix`
- `hosts/yitaishi/services.nix`
- `hosts/yitaishi/hardware.nix`
- `hosts/yitaishi/boot.nix`
- `hosts/yitaishi/power.nix`
- `hosts/yitaishi/graphics.nix`
- `hosts/yitaishi/gaming.nix`
- `hosts/yitaishi/audio.nix`
- `modules/audio/default.nix`
- `modules/audio/io.nix`
- `modules/audio/easyeffects.nix`
- `modules/audio/plugins.nix`
- `modules/audio/home.nix`
- `modules/audio/amplitube.nix`
- `modules/audio/packages/`
- `modules/desktop.nix`
- `modules/desktop/greetd.nix`
- `modules/desktop/umbriel.nix`
- `modules/desktop/dms.nix`
- `users/programs/dms.nix`
- `modules/desktop/lan-mouse.nix`
- `modules/services/ai/llama-cpp.nix`
- `packages/llama-cpp/default.nix`
- `modules/services/ai/sd-cpp.nix`
- `modules/services/ai/models.nix`
