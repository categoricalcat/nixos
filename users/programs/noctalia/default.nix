{
  inputs,
  pkgs,
  lib,
  config,
  ...
}:

let
  c = name: "#${(import ../../../modules/theme.nix).${name}}";
  dmsTheme = (import ../dms/theme.nix).dark;
  dmsSettings = builtins.fromJSON (builtins.readFile ../dms/settings.json);
  dmsBar = lib.head dmsSettings.barConfigs;
  dmsWidget =
    id:
    lib.findFirst (w: (w.id or w) == id) (throw "noctalia: DMS bar has no ${id} widget") (
      dmsBar.leftWidgets ++ dmsBar.centerWidgets ++ dmsBar.rightWidgets
    );
  workspaceSwitcher = dmsWidget "workspaceSwitcher";
  controlCenter = dmsWidget "controlCenterButton";
  # DMS color codes (quickshell/Common/Theme.qml) -> Noctalia color roles
  dmsColor =
    code:
    {
      s = "surface";
      sc = "surface_container";
      sec = "secondary";
    }
    .${code};
  capsuleFill = dmsColor dmsSettings.widgetBackgroundColor;
  # DMS bar widget id -> Noctalia bar entry
  barEntry = {
    launcherButton = "launcher";
    workspaceSwitcher = "taskbar";
    focusedWindow = "active_window";
    music = "media";
    clock = "clock";
    weather = "weather";
    cpuTemp = "temp";
    cpuUsage = "cpu";
    memUsage = "ram";
    battery = "battery";
    spacer = "spacer";
    systemTray = "tray";
    notificationButton = "notifications";
    clipboard = "clipboard";
    controlCenterButton = "group:control_center_group";
    powerMenuButton = "session";
  };
  barSection = widgets: map (w: barEntry.${w.id or w}) (lib.filter (w: w.enabled or true) widgets);
  noctaliaConfig = fromTOML (builtins.readFile ./config.toml);
  animRate = config.desktop.animationRate;
  inherit (config.host) barScreenPreferences;
  barMonitorSettings = lib.optionalAttrs (barScreenPreferences != [ "all" ]) {
    enabled = false;
    monitor = lib.genAttrs barScreenPreferences (_: {
      enabled = true;
    });
  };
in
assert lib.assertMsg workspaceSwitcher.showWorkspaceApps
  "noctalia: the taskbar mirrors the DMS workspaceSwitcher only with showWorkspaceApps";
{
  imports = [
    inputs.noctalia.homeModules.default
  ];

  config = {
    # Nix sets every theme-derived Noctalia key and custom v2 palette directly.
    stylix.targets.noctalia.enable = false;

    programs.noctalia = {
      enable = true;
      systemd.enable = true;

      # DMS owns the bar layout and color roles; config.toml holds only Noctalia-specific keys.
      settings = lib.recursiveUpdate noctaliaConfig {
        bar.main = {
          start = barSection dmsBar.leftWidgets;
          center = barSection dmsBar.centerWidgets;
          end = barSection dmsBar.rightWidgets;
          position = lib.elemAt [
            "top"
            "bottom"
            "left"
            "right"
          ] dmsBar.position;
          auto_hide = dmsBar.autoHide;
          background_opacity = dmsBar.transparency * 1.0;
          border_width = if dmsBar.borderEnabled then dmsBar.borderThickness * 1.0 else 0.0;
          capsule_fill = capsuleFill;
          capsule_opacity = dmsBar.widgetTransparency;
          shadow = dmsBar.shadowIntensity > 0;
          font_weight = dmsSettings.fontWeight;
          capsule_group = [
            {
              enabled = true;
              id = "control_center_group";
              fill = capsuleFill;
              opacity = dmsBar.widgetTransparency;
              padding = 8.0;
              members =
                lib.optional controlCenter.showNetworkIcon "network"
                ++ lib.optional controlCenter.showBluetoothIcon "bluetooth"
                ++ lib.optional controlCenter.showAudioIcon "output_volume"
                ++ lib.optional controlCenter.showMicIcon "input_volume"
                ++ lib.optional controlCenter.showBrightnessIcon "brightness"
                ++ [ "control-center" ];
            }
          ];
        }
        // barMonitorSettings;

        widget = {
          taskbar = {
            type = "taskbar";
            group_by_workspace = true;
            hide_empty_workspaces = workspaceSwitcher.showOccupiedWorkspacesOnly;
            show_workspace_label = workspaceSwitcher.showWorkspaceIndex || workspaceSwitcher.showWorkspaceName;
            label_source = if workspaceSwitcher.showWorkspaceIndex then "id" else "name";
            # DMS groups same-app windows when unset.
            group_single_icon_per_app = workspaceSwitcher.groupWorkspaceApps or true;
            occupied_color = dmsColor workspaceSwitcher.workspaceOccupiedColorMode;
            empty_color = dmsColor workspaceSwitcher.workspaceUnfocusedColorMode;
          };
          active_window.display =
            if (dmsWidget "focusedWindow").focusedWindowShowIcon then "icon_and_text" else "text_only";
          brightness.show_label = controlCenter.showBrightnessPercent;
          input_volume.show_label = controlCenter.showMicPercent;
          output_volume.show_label = controlCenter.showAudioPercent;
          network.vpn_status = if controlCenter.showVpnIcon then "both" else "hidden";
        };

        shell = {
          font_family =
            (import ../../../modules/theme-assets.nix { inherit inputs pkgs; }).fonts.sansSerif.name;
          animation = {
            enabled = animRate > 0.0;
            speed = if animRate > 0.0 then (1.0 / animRate) else 0.0;
          };
        };
        wallpaper.default.path = "${config.stylix.image}";
      };

      customPalettes.yimoka = {
        version = 2;
        base = "Yimoka";
        dark = {
          inherit (dmsTheme)
            primary
            secondary
            tertiary
            error
            surface
            ;
          on_primary = dmsTheme.primaryText;
          on_secondary = dmsTheme.primaryText;
          on_tertiary = dmsTheme.primaryText;
          on_error = dmsTheme.primaryText;
          on_surface = dmsTheme.surfaceText;
          surface_container = dmsTheme.surfaceContainer;
          on_surface_variant = dmsTheme.surfaceVariantText;
          outline_variant = dmsTheme.outlineVariant;
          shadow = dmsTheme.background;
          hover = dmsTheme.surfaceContainerHigh;
          on_hover = dmsTheme.surfaceText;
          terminal = {
            foreground = c "base05";
            background = c "base00";
            cursor = c "base05";
            cursor_text = c "base00";
            selection_fg = c "base05";
            selection_bg = c "base02";
            normal = {
              black = c "base00";
              red = c "base08";
              green = c "base0B";
              yellow = c "base0A";
              blue = c "base0D";
              magenta = c "base0E";
              cyan = c "base0C";
              white = c "base05";
            };
            bright = {
              black = c "base03";
              red = c "base08";
              green = c "base0B";
              yellow = c "base0A";
              blue = c "base0D";
              magenta = c "base0E";
              cyan = c "base0C";
              white = c "base07";
            };
          };
        };
      };
    };
  };
}
