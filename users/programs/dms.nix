{
  inputs,
  pkgs,
  lib,
  config,
  theme,
  ...
}:

let
  inherit (config.host) barScreenPreferences;
  themeAssets = import ../../modules/theme-assets.nix { inherit inputs pkgs; };
  yimokaTheme = import ./dms/theme.nix { inherit theme; };
  dmsSettings = builtins.fromJSON (builtins.readFile ./dms/settings.json);
  inherit (fromTOML (builtins.readFile ./noctalia/config.toml)) nightlight;
  dmsNightMode = {
    nightModeEnabled = nightlight.enabled;
    nightModeAutoEnabled = !nightlight.force;
    nightModeAutoMode = "location";
    nightModeTemperature = nightlight.temperature_night;
    nightModeHighTemperature = nightlight.temperature_day;
  };
  inherit (config.desktop.animation) baseMs scaleMs;
in
{
  systemd.user.services.awww = {
    Unit = {
      Description = "awww wallpaper daemon";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };

    Service = {
      ExecStart = lib.getExe' pkgs.awww "awww-daemon";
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

    enableSystemMonitoring = lib.mkDefault true; # System monitoring widgets (dgop)
    enableVPN = lib.mkDefault true; # VPN management widget
    enableDynamicTheming = lib.mkDefault true; # Wallpaper-based theming (matugen)
    enableAudioWavelength = lib.mkDefault true; # Audio visualizer (cava)
    enableCalendarEvents = lib.mkDefault true; # Calendar integration (khal)

    settings = lib.mapAttrsRecursive (_: lib.mkDefault) (
      lib.recursiveUpdate dmsSettings {
        customThemeFile = "${pkgs.writeText "yimoka.json" (builtins.toJSON yimokaTheme)}";
        lockScreenInactiveColor = yimokaTheme.dark.background;
        cursorSettings = {
          inherit (themeAssets.cursor) size;
          theme = themeAssets.cursor.name;
        };
        fontFamily = themeAssets.fonts.sansSerif.name;
        monoFontFamily = themeAssets.fonts.monospace.name;
        barConfigs = map (bar: bar // { screenPreferences = barScreenPreferences; }) dmsSettings.barConfigs;
        # DMS treats [ "all" ] and [ ] here as every output.
        screenPreferences = lib.genAttrs [
          "notifications"
          "osd"
          "toast"
          "lockScreen"
          "notepad"
        ] (_: barScreenPreferences);
        animationDuration = scaleMs baseMs;
        popoutAnimationDuration = scaleMs 150;
        modalAnimationDuration = scaleMs 150;
      }
    );
  };
}
