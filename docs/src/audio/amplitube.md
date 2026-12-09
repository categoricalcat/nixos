# AmpliTube 5 on NixOS

AmpliTube 5 is a Windows application. On `yitaishi`, `modules/audio/amplitube.nix` provides a dedicated Wine prefix (`~/.local/share/wineprefixes/ik-multimedia`), yabridge for REAPER, WineASIO over PipeWire JACK, and two app launchers: **IK Product Manager** and **AmpliTube 5**. Signing in, installing, and authorizing stay in IK Product Manager because they need an IK account; nothing account-related goes into Git or the Nix store.

## Setup

1. Rebuild `yitaishi`: run `su -`, then `nh os switch /mnt/smb/the.files/nixos`. A plain `nh os switch` builds `programs.nh.flake` (`/home/yi/the.files/nixos`), so update that clone first if you use it.
1. Open **IK Product Manager** from the app launcher. The first launch creates the prefix and installs Product Manager silently. Sign in, then install and authorize AmpliTube 5 with the default paths.
1. Open **AmpliTube 5** from the app launcher and select WineASIO in its audio settings.

For REAPER, the `yabridge-sync` user service bridges the prefix's VST3 folder into `~/.vst3/yabridge` at login, after every rebuild, and whenever an installation changes the plugin. REAPER does not expand `~` in its VST path, so the entry has to be `/home/yi/.vst3`. Clear REAPER's VST cache and rescan once. Do not add the raw Wine prefix to REAPER's plugin paths.

## Behavior

- AmpliTube launches directly as its own window without a Wine virtual desktop wrapper.
- WineASIO follows the PipeWire graph at 48,000 Hz and 128 samples (`modules/audio/default.nix`). `modules/audio/amplitube.nix` enforces fixed buffer size (`on`) and disables JACK autostart (`off`) via both environment variables and registry defaults so WineASIO always tracks the PipeWire quantum rather than negotiating its own buffer size.
- Wine's menu builder is disabled, so the IK installers create no extra launchers or file associations. Wine Mono and Gecko are skipped when the prefix is created; none of the IK software needs them, and Wine still offers to install them the first time a program does.
- The launchers report problems, such as AmpliTube not being installed yet, as desktop notifications. Wine and WineASIO output, including WineASIO's JACK connection errors, goes to the journal: `journalctl --user -t amplitube-5` (or `-t ik-product-manager`).

## Maintenance

- Update IK software from IK Product Manager; the sync service picks up new plugin files on its own.

- Plugin folders are declared in Nix and `~/.config/yabridgectl/config.toml` is read-only, so `yabridgectl add` does not apply. `yabridgectl status` still works, and `journalctl --user -u yabridge-sync` shows the sync log.

- Preserve the whole prefix; it contains installed files, registry state, and authorization. Recreating it means installing and authorizing again.

- If Product Manager reports download-path error 108, download AmpliTube from the IK account's My Products or Past Releases page, extract it, run its installer in the prefix, then authorize in Product Manager:

  ```bash
  WINEPREFIX=~/.local/share/wineprefixes/ik-multimedia WINEDLLOVERRIDES=winemenubuilder.exe=d \
    nix shell nixpkgs#wineWow64Packages.staging -c wine "<installer.exe>"
  ```
