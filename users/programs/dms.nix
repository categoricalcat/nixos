{
  inputs,
  pkgs,
  lib,
  config,
  ...
}:

let
  themeAssets = import ../../modules/theme-assets.nix { inherit inputs pkgs; };
  yimokaTheme = import ./dms/theme.nix;
  dmsSettings = builtins.fromJSON (builtins.readFile ./dms/settings.json);
  inherit (fromTOML (builtins.readFile ./noctalia/config.toml)) nightlight;
  dmsNightMode = {
    nightModeEnabled = nightlight.enabled;
    nightModeAutoEnabled = !nightlight.force;
    nightModeAutoMode = "location";
    nightModeTemperature = nightlight.temperature_night;
    nightModeHighTemperature = nightlight.temperature_day;
  };
  animRate = config.desktop.animationRate;
  scale = ms: if animRate <= 0.0 then 0 else lib.trivial.max 1 (builtins.floor (ms * animRate));
in
{
  systemd.user.services.awww = {
    Unit = {
      Description = "awww wallpaper daemon";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };

    Service = {
      ExecStart = "${pkgs.awww}/bin/awww-daemon";
      Restart = "on-failure";
      RestartSec = 1;
    };

    Install = {
      WantedBy = [ "graphical-session.target" ];
    };
  };

  # Nix sets every theme-derived DMS key; the Stylix target writes the same keys.
  stylix.targets.dank-material-shell.enable = false;

  home = {
    sessionVariables = {
      QS_ICON_THEME = themeAssets.icons.dark;
    };

    # Night-mode settings are declarative (SSOT: noctalia/config.toml), but session.json
    # also holds runtime state, so merge instead of overwrite. Fresh state bootstraps
    # location automation via geoclue (dms is allowed in geoclue2.appConfig); stored
    # coordinates win and disable IP location.
    activation.mergeDmsNightMode = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      merge_dms_night_mode() {
        local target="${config.xdg.stateHome}/dms/session.json"
        local tmp
        mkdir -p "$(dirname "$target")"
        [ -s "$target" ] || echo '{}' > "$target"
        tmp=$(mktemp "$target.XXXXXX")
        if ${lib.getExe pkgs.jq} --argjson nightMode ${lib.escapeShellArg (builtins.toJSON dmsNightMode)} '
          . + $nightMode +
          (if (.latitude != null and .latitude != 0) then
             {nightModeUseIPLocation: false}
           elif (.nightModeUseIPLocation == null) then
             {nightModeUseIPLocation: true}
           else
             {}
           end)
        ' "$target" > "$tmp"; then
          mv "$tmp" "$target"
        else
          rm -f "$tmp"
          echo "mergeDmsNightMode: $target is not valid JSON, skipping" >&2
        fi
      }
      run merge_dms_night_mode
    '';
  };

  systemd.user.services.dms = {
    Service = {
      Environment = [
        "XDG_DATA_DIRS=/etc/profiles/per-user/${config.home.username}/share:/run/current-system/sw/share"
        "QS_ICON_THEME=${themeAssets.icons.dark}"
      ];
    };
  };

  programs.dank-material-shell = {
    enable = true;

    systemd.enable = true;

    enableSystemMonitoring = true; # System monitoring widgets (dgop)
    enableVPN = true; # VPN management widget
    enableDynamicTheming = true; # Wallpaper-based theming (matugen)
    enableAudioWavelength = true; # Audio visualizer (cava)
    enableCalendarEvents = true; # Calendar integration (khal)

    settings = lib.recursiveUpdate dmsSettings {
      customThemeFile = "${pkgs.writeText "yimoka.json" (builtins.toJSON yimokaTheme)}";
      lockScreenInactiveColor = yimokaTheme.dark.background;
      cursorSettings = {
        inherit (themeAssets.cursor) size;
        theme = themeAssets.cursor.name;
      };
      fontFamily = themeAssets.fonts.sansSerif.name;
      monoFontFamily = themeAssets.fonts.monospace.name;
      barConfigs = map (
        bar: bar // { screenPreferences = config.host.barScreenPreferences; }
      ) dmsSettings.barConfigs;
      animationDuration = scale 250;
      popoutAnimationDuration = scale 150;
      modalAnimationDuration = scale 150;
    };
  };
}
