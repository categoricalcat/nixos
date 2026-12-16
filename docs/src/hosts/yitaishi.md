# Host Profile: yitaishi (Workstation & Studio)

`yitaishi` is the primary desktop workstation, remote Nix build node, real-time pro-audio studio (DAW), and gaming/racing simulation rig.

______________________________________________________________________

## 1. System & Hardware Specifications

| Component               | Specification                                                                                           |
| ----------------------- | ------------------------------------------------------------------------------------------------------- |
| **Role**                | Workstation, Remote Nix Builder, Audio Studio, Sim Racing, VR                                           |
| **Architecture**        | `x86_64-linux` (AMD Ryzen CPU + AMD Radeon RX 7900 XTX)                                                 |
| **GPU / Acceleration**  | AMD Radeon RX 7900 XTX (24 GB VRAM, gfx1100, ROCm / HIP enabled)                                        |
| **Kernel & Boot**       | `linuxPackages_latest` kernel rebuilt with `PREEMPT_RT` (musnix), Lanzaboote UEFI Secure Boot (`sbctl`) |
| **Filesystems**         | Btrfs root (`2e6f5a45-d509-48fb-ac15-47788d92fd95`) with `@` and `@home` subvolumes                     |
| **Mounted Drives**      | `/mnt/slowass` (XFS), `/mnt/jooj` (XFS), `/mnt/windows` (NTFS3 automount)                               |
| **Swap & Memory**       | Dedicated Swap partition (`a33ec516-9670-4fd7-90ce-e94d7b245051`) + ZRAM                                |
| **Power Profile**       | Ultra-performance zero-power-saving policy (`tuned`, ASPM off, boost locked)                            |
| **Secrets Integration** | Sops-nix with PQ age identity (`/persist/keys/sops/age-pq.key`)                                         |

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

- **Compositor & Shell**: Umbriel Wayland scrolling-tiling compositor (`inputs.umbriel`) paired with DankMaterialShell (`inputs.dms`); the bar shows on `DP-1` only (`host.barScreenPreferences`).
- **tuigreet**: Clean, lightweight TUI login manager powered by greetd; boots straight into Umbriel as `yi` (`desktop.autologinUser`).
- **Stylix Theming**: Dark polarity base16 theme (`theme.nix`), custom fonts and cursors (`theme-assets.nix`), GTK/Qt/GRUB/Plymouth targets enabled.
- **Lan Mouse KVM**: Software KVM configured to seamlessly move cursor across the right screen boundary onto laptop `yixiaoqing`.
- **FIDO2 Authentication**: PAM U2F authentication enabled for system login (`sudo` is disabled gang-wide; local root elevation uses `su -` with `/persist/keys/passwords/root`).

______________________________________________________________________

## 4. Pro-Audio Production DAW Studio

Configured via `modules/audio/default.nix` (realtime, PipeWire, WirePlumber, PAM), `modules/audio/plugins.nix` (packages, custom derivations from `modules/audio/packages/`, Audio Assault data links), `modules/audio/home.nix` (yi's MIDI library and plugin folders), and `modules/audio/amplitube.nix` (Wine/yabridge/WineASIO):

### 4.1 Real-Time Kernel & Low-Latency PipeWire

- **Musnix Integration**: Real-time audio kernel privileges, thread priority tuning, `rtcqs` system diagnostic tool.
- **PipeWire Studio Tuning**:
  - Sample Rate: **96,000 Hz** bit-perfect audio processing.
  - Quantum Buffer: **256 samples** (~2.67 ms latency at 96kHz).
  - Realtime Kit (`rtkit`) priority boosting (from `modules/desktop.nix`).

### 4.2 Production Tools & Plugin Ecosystem

- **DAWs & Audio Editors**: Reaper, Tenacity.
- **MIDI Composition & Sequencing**: LMMS, Giada, Seq66, QMidiArp, Helio Workstation, MIDIVisualizer.
- **Drum Synthesis & Samplers**: MT-PowerDrumKit 2.1.5.3 (VST3), Drum Locker 1.0.3 (VST3, LV2), Versilian Virtuosity Drums 0.925 (SFZ via `sfizz-ui` VST3/LV2 and `sfizz_jack`), DrumGizmo (CrocellKit, MuldjordKit multi-mic drumkits), AVL Drumkits, Hydrogen, Geonkick, Drumkv1.
- **Synthesizers & Processors**: Vital, Surge-XT, Helm, Odin2, Dexed, Cardinal, Stochas, Fluidsynth, LSP-Plugins suite, Calf Studio Gear, Dragonfly Reverb, Guitarix, ToneLib, Neural Amp Modeler LV2, ChowDSP.
- **Guitar Rig**: Rustortion (standalone, VST3, CLAP), Amp Locker 1.6.0 (standalone, VST3, LV2), KPP (Kapitonov Plugins Pack: tubeAmp profiler and pedals).
- **Windows Amp Compatibility**: AmpliTube 5 runs from a dedicated `yi` Wine prefix, bridges its VST3 into REAPER with yabridge, and uses WineASIO over PipeWire JACK in standalone mode.
- **MIDI Controller**: Novation Launchkey Mk4 25 — port layout, REAPER HUI control surface, firmware updates: [MIDI Controllers](../audio/midi-controllers.md).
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
- **Vulkan llama-cpp Router (`services.llama-cpp-node`)**: Serves `cyrogen-vesper-31b-uncensored` (`Kainxkitsune/Cyrogen-Vesper-31B:Q4_K_M`, 65,536 context, `reasoning=off`, `tools=false`; VRAM and speed unmeasured) and `qwen4-35b-a3b` (`unsloth/Qwen4-35B-A3B-GGUF:UD-IQ4_XS`, 32,768 context, `reasoning-effort = xhigh`, engram tensor `per_layer_token_embd` on CPU via `-ot`; VRAM and speed unmeasured) on RX 7900 XTX (`24 GiB` VRAM, `--device Vulkan0`, `--split-mode none`, `--models-max 1`, 5-minute idle unload), bound to `127.0.0.1:11436` and Tailscale `100.69.0.4:11436` (`tailscale0`). `yitaishi` runs inference and `nix-builder` compute only (zero local `opencode` or `dsh` daemons, packages, or agent secrets); desktop sessions connect to `https://opencode.aset.love` and `https://dsh.aset.love` on `yifuwuqi`, where Qwen4 offloads only light auxiliary and short bounded subagent calls back to `yifuwuqi`'s `qwen3.5-9b` (keeping heavy work on `yitaishi` so `yifuwuqi`'s ~8.5 tok/s APU never stalls the session).
- **Vulkan stable-diffusion.cpp Server (`services.sd-cpp-node`)**: Serves uncensored `chroma1-hd` (`silveroxides/Chroma1-HD-GGUF:Chroma1-HD-Q8_0.gguf` + `t5-v1_1-xxl-encoder-Q8_0.gguf` + `ae.safetensors`) via `sd-server` (`--backend vulkan0`, `--offload-to-cpu`, `--flash-attn on`, `--vae-tiling`) on port `11437` (`tailscale0` + `localhost`), including its pinned native Web UI at `https://sd-cpp.aset.love`. CPU-backed parameters are cached on the GPU during sampling and reclaimed afterward, saturating the RX 7900 XTX without permanently blocking LLM inference.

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
- `modules/audio/default.nix`
- `modules/audio/plugins.nix`
- `modules/audio/home.nix`
- `modules/audio/amplitube.nix`
- `modules/audio/packages/`
- `modules/desktop.nix`
- `modules/desktop/greetd.nix`
- `modules/desktop/umbriel.nix`
- `modules/desktop/dms.nix`
- `users/programs/dms.nix`
- `modules/services/lan-mouse.nix`
- `modules/services/ai/llama-cpp.nix`
- `modules/services/ai/sd-cpp.nix`
- `modules/services/ai/models.nix`
