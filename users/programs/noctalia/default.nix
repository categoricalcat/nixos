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
  dmsDock = lib.head dmsSettings.dockConfigs;
  allBarWidgets = dmsBar.leftWidgets ++ dmsBar.centerWidgets ++ dmsBar.rightWidgets;
  dmsWidget =
    id:
    lib.findFirst (w: (w.id or w) == id) (throw "noctalia: DMS bar has no ${id} widget") allBarWidgets;
  dmsWidgetOrEmpty = id: lib.findFirst (w: (w.id or w) == id) { } allBarWidgets;
  workspaceSwitcher = dmsWidget "workspaceSwitcher";
  controlCenter = dmsWidget "controlCenterButton";
  focusedWindow = dmsWidget "focusedWindow";
  musicWidget = dmsWidget "music";
  clockWidget = dmsWidget "clock";
  batteryWidget = dmsWidgetOrEmpty "battery";

  # DMS color codes (quickshell/Common/Theme.qml) -> Noctalia color roles
  dmsColor =
    code:
    {
      s = "surface";
      sc = "surface_container";
      sec = "secondary";
      pri = "primary";
      primary = "primary";
      ter = "tertiary";
      tertiary = "tertiary";
    }
    .${code};
  capsuleFill = dmsColor dmsSettings.widgetBackgroundColor;

  # DMS Theme.qml bar geometry & typography formulas (snapEven at 1x logical grid)
  roundInt = x: builtins.floor (x + 0.5);
  evenInt = x: 2 * builtins.floor (x / 2.0 + 0.5);
  dmsWidgetH = evenInt (lib.max 20.0 (26.0 + dmsBar.innerPadding * 0.6));
  dmsBarH = evenInt (
    lib.max (dmsWidgetH + dmsBar.innerPadding + 4.0) (48.0 - 4.0 - (8.0 - dmsBar.innerPadding))
  );
  dmsEdgeSpacing = if dmsBar.attachToScreenEdge or false then 0 else dmsBar.spacing or 4;
  transparentBar = (dmsBar.noBackground or false) || dmsBar.transparency == 0;
  pillEdgeInset = (dmsBarH - dmsWidgetH) / 2;
  dmsIconPx = evenInt ((dmsBarH / 48.0) * (24.0 - 6.0) * (dmsBar.iconScale or 1.0));
  barScale = dmsIconPx / 16.0;
  dmsTextPx =
    let
      s = dmsBarH / 48.0;
      base =
        if s <= 0.75 then
          12.0 * 0.9
        else if s >= 1.25 then
          14.0
        else
          12.0;
    in
    roundInt (base * (dmsBar.fontScale or 1.0));
  dmsPillPad = roundInt ((dmsBar.widgetPadding or 8) * (dmsWidgetH / 30.0));
  capsulePadding = dmsPillPad / barScale;
  dmsShapeScale = (dmsSettings.radiusStrength or 50) / 50.0;
  dmsPillRadius =
    if dmsBar.squareCorners or false then
      0.0
    else if dmsWidgetH < 28 then
      lib.min (roundInt (12.0 * dmsShapeScale) * 1.0) (dmsWidgetH / 2.0)
    else
      null;

  # DMS bar widget id -> Noctalia bar entry
  barEntry = {
    launcherButton = "launcher";
    workspaceSwitcher =
      if workspaceSwitcher.showWorkspaceApps or false then "taskbar" else "workspaces";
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

  controlCenterMembers =
    lib.optional (controlCenter.showNetworkIcon or true) "network"
    ++ lib.optional (controlCenter.showBluetoothIcon or true) "bluetooth"
    ++ lib.optional (controlCenter.showAudioIcon or true) "output_volume"
    ++ lib.optional (controlCenter.showMicIcon or false) "input_volume"
    ++ lib.optional (controlCenter.showBrightnessIcon or false) "brightness"
    ++ lib.optional (controlCenter.showBatteryIcon or false) "battery"
    ++ lib.optional (controlCenter.showScreenSharingIcon or true) "privacy"
    ++ lib.optional (controlCenter.showIdleInhibitorIcon or false) "caffeine"
    ++ lib.optional (controlCenter.showDoNotDisturbIcon or false) "notifications";

  showWorkspaceLabels =
    (workspaceSwitcher.showWorkspaceIndex or false) || (workspaceSwitcher.showWorkspaceName or false);
  workspaceStyle = {
    label_source = if workspaceSwitcher.showWorkspaceIndex or false then "id" else "name";
    occupied_color = dmsColor workspaceSwitcher.workspaceOccupiedColorMode;
    empty_color = dmsColor workspaceSwitcher.workspaceUnfocusedColorMode;
  };

  edgeName = idx: lib.elemAt [ "top" "bottom" "left" "right" ] idx;

  timeFmt =
    (if (dmsSettings.clockFormat or "24h") == "12h" then "%-I:%M" else "%H:%M")
    + lib.optionalString (dmsSettings.showSeconds or false) ":%S"
    + lib.optionalString ((dmsSettings.clockFormat or "24h") == "12h") " %p";
  dateFmt =
    let
      raw = dmsSettings.clockDateFormat or "";
    in
    if raw == "" then
      "%A, %x"
    else
      builtins.replaceStrings
        [
          "dddd"
          "ddd"
          "dd"
          "d"
          "MMMM"
          "MMM"
          "MM"
          "yyyy"
        ]
        [
          "%A"
          "%a"
          "%d"
          "%-d"
          "%B"
          "%b"
          "%m"
          "%Y"
        ]
        raw;

  popupOpacity = (dmsSettings.popupTransparency or 1.0) * 1.0;
  animRate = config.desktop.animationRate;
  inherit (config.host) barScreenPreferences;
  baseNoctalia = inputs.noctalia.packages.${pkgs.stdenv.hostPlatform.system}.default;
in
{
  imports = [
    inputs.noctalia.homeModules.default
  ];

  config = {
    # Nix sets every theme-derived Noctalia key and custom v2 palette directly.
    stylix.targets.noctalia.enable = false;

    systemd.user.services.noctalia.Service.Environment = [
      "XDG_DATA_DIRS=/etc/profiles/per-user/${config.home.username}/share:/run/current-system/sw/share"
    ];

    programs.noctalia = {
      enable = true;
      systemd.enable = true;

      # Patch libheif into .noctalia-wrapped's DT_RUNPATH so dlopen("libheif.so.1")
      # decodes HEIC/HEIF/AVIF without rebuilding C++ or leaking LD_LIBRARY_PATH.
      package =
        pkgs.runCommand "${baseNoctalia.name}-heif"
          {
            nativeBuildInputs = [ pkgs.patchelf ];
            inherit (baseNoctalia) meta;
          }
          ''
            mkdir -p "$out/bin"
            ln -s ${baseNoctalia}/libexec ${baseNoctalia}/share "$out/"
            cp ${baseNoctalia}/bin/.noctalia-wrapped "$out/bin/.noctalia-wrapped"
            chmod u+w "$out/bin/.noctalia-wrapped"
            patchelf --add-rpath ${lib.makeLibraryPath [ pkgs.libheif ]} "$out/bin/.noctalia-wrapped"
            substitute ${baseNoctalia}/bin/noctalia "$out/bin/noctalia" \
              --replace-fail "${baseNoctalia}/bin/.noctalia-wrapped" "$out/bin/.noctalia-wrapped"
            chmod +x "$out/bin/noctalia"
          '';

      extraPackages = [
        pkgs.ddcutil
        pkgs.dconf
        pkgs.fontconfig
        pkgs.glib
        pkgs.gpu-screen-recorder
        pkgs.imagemagick
        pkgs.mpv
        pkgs.mpvpaper
        pkgs.python3
        pkgs.slurp
        pkgs.wl-clipboard
      ]
      ++ lib.optional (config.programs.umbriel.enable or false) config.programs.umbriel.package;

      # DMS owns layout, geometry, and shell/theme behavior; config.toml holds Noctalia-only keys.
      settings = lib.recursiveUpdate (fromTOML (builtins.readFile ./config.toml)) {
        accessibility.font_scale = (dmsSettings.fontScale or 1.0) * 1.0;

        audio = {
          enable_overdrive = false;
          enable_sounds = dmsSettings.soundsEnabled or true;
          enable_notification_sounds = dmsSettings.soundNewNotification or true;
          enable_volume_sounds = dmsSettings.soundVolumeChanged or true;
          enable_power_sounds = dmsSettings.soundPluggedIn or true;
        };

        bar.main = {
          start = barSection dmsBar.leftWidgets;
          center = barSection dmsBar.centerWidgets;
          end = barSection dmsBar.rightWidgets;
          position = edgeName dmsBar.position;
          layer = if dmsBar.useOverlayLayer or false then "overlay" else "top";
          auto_hide = dmsBar.autoHide;
          auto_hide_delay_ms = dmsBar.autoHideDelay or 250;
          thickness = if transparentBar then dmsWidgetH else dmsBarH;
          capsule_thickness = if transparentBar then 1.0 else (dmsWidgetH * 1.0) / dmsBarH;
          margin_edge = if transparentBar then dmsEdgeSpacing + pillEdgeInset else dmsEdgeSpacing;
          margin_opposite_edge =
            if transparentBar then
              lib.max 0 (pillEdgeInset + (dmsBar.bottomGap or 0))
            else
              lib.max 0 (dmsBar.bottomGap or 0);
          margin_ends = lib.max 0 (dmsBar.barLengthPadding or 0);
          padding =
            let
              raw =
                if dmsSettings.barInsetPaddingSyncAll or false then
                  dmsSettings.barInsetPaddingShared or (-1)
                else
                  dmsBar.barInsetPadding or (-1);
            in
            if raw < 0 then roundInt (lib.max 4.0 (dmsBar.innerPadding * 0.8)) else raw;
          widget_spacing = 4;
          radius = if dmsBar.squareCorners or false then 0 else 80;
          concave_edge_corners = dmsBar.gothCornersEnabled or false;
          background_opacity = if dmsBar.noBackground or false then 0.0 else dmsBar.transparency * 1.0;
          border_width = if dmsBar.borderEnabled then dmsBar.borderThickness * 1.0 else 0.0;
          capsule = !(dmsBar.noBackground or false);
          capsule_fill = capsuleFill;
          capsule_opacity = dmsBar.widgetTransparency * 1.0;
          capsule_padding = capsulePadding;
          shadow = dmsBar.shadowIntensity > 0;
          scale = barScale;
          font_scale = (dmsTextPx / 14.0) / barScale;
          font_weight = dmsSettings.fontWeight;
          capsule_group = [
            {
              enabled = true;
              id = "control_center_group";
              fill = capsuleFill;
              opacity = dmsBar.widgetTransparency * 1.0;
              padding = capsulePadding;
              widget_spacing = 4;
              members = if controlCenterMembers != [ ] then controlCenterMembers else [ "control-center" ];
            }
          ];
        }
        // lib.optionalAttrs (dmsPillRadius != null) {
          capsule_radius = dmsPillRadius / barScale;
        }
        // lib.optionalAttrs (barScreenPreferences != [ "all" ]) {
          enabled = false;
          monitor = lib.genAttrs barScreenPreferences (_: {
            enabled = true;
          });
        };

        battery.warning_threshold = dmsSettings.batteryCriticalThreshold or 10;

        bluetooth.connect_when_enabled = true;

        brightness.enable_ddcutil = true;

        calendar = {
          enabled = true;
          reminders.enabled = true;
        };

        control_center = {
          show_avatar_border = (dmsSettings.avatarRing or "none") != "none";
          calendar.show_week_numbers = dmsSettings.showWeekNumber or false;
          media.show_visualizer = dmsSettings.audioVisualizerEnabled or true;
        };

        dock = {
          inherit (dmsDock) enabled magnification;
          position = edgeName dmsDock.position;
          active_monitor_only = dmsDock.isolateDisplays;
          icon_size = dmsDock.iconSize;
          cross_axis_padding = dmsDock.spacing;
          main_axis_padding = dmsDock.spacing * 2;
          item_spacing = dmsDock.itemSpacing;
          margin_edge = dmsDock.margin;
          margin_ends = 0;
          background_opacity = dmsDock.transparency * 1.0;
          auto_hide = dmsDock.autoHide;
          smart_auto_hide = dmsDock.smartAutoHide;
          layer = if dmsDock.useOverlayLayer then "overlay" else "top";
          border_width = if dmsDock.borderEnabled then dmsDock.borderThickness * 1.0 else 0.0;
          shadow = true;
          show_running = dmsDock.showRunningApps or true;
          show_dots = (dmsDock.indicatorStyle or "circle") != "none";
          show_instance_count = true;
          launcher_position = if dmsDock.launcherEnabled then "start" else "none";
          magnification_scale = (dmsDock.magnificationScale or 130) / 100.0;
        };

        idle.pre_action_fade_seconds =
          if (dmsSettings.fadeToLockEnabled or true) || (dmsSettings.fadeToDpmsEnabled or true) then
            (dmsSettings.fadeToLockGracePeriod or 5) * 1.0
          else
            0.0;

        lockscreen = {
          enabled = true;
          fingerprint = dmsSettings.enableFprint or false;
          blurred_desktop = dmsSettings.lockScreenBlurInactiveBackground or false;
          tint_color = dmsTheme.background;
          tint_intensity = (dmsSettings.lockScreenScrimOpacity or 40) / 100.0;
        };

        notification = {
          background_opacity = popupOpacity;
          border = dmsSettings.blurBorderEnabled or false;
          follow_focused_output = dmsSettings.notificationFocusedMonitor or false;
          history_retention_hours = (dmsSettings.notificationHistoryMaxAgeDays or 7) * 24;
          layer = if dmsSettings.notificationOverlayEnabled or false then "overlay" else "top";
          position = lib.elemAt [
            "top_right"
            "bottom_right"
            "top_left"
            "bottom_left"
          ] (dmsSettings.notificationPopupPosition or 0);
          show_progress_bar = dmsSettings.notificationShowTimeoutBar or false;
        };

        osd = {
          background_opacity = popupOpacity;
          border = dmsSettings.blurBorderEnabled or false;
          position =
            {
              "0" = "top_right";
              "1" = "bottom_right";
              "2" = "top_left";
              "3" = "bottom_left";
              "4" = "top_center";
              "5" = "bottom_center";
              "6" = "center";
            }
            .${toString (dmsSettings.osdPosition or 5)};
          kinds = {
            bluetooth = true;
            brightness = dmsSettings.osdBrightnessEnabled or true;
            caffeine = dmsSettings.osdIdleInhibitorEnabled or true;
            dnd = dmsSettings.osdDoNotDisturbEnabled or false;
            keyboard_layout = dmsSettings.osdKeyboardLayoutEnabled or false;
            lock_keys = (dmsSettings.osdCapsLockEnabled or true) || (dmsSettings.osdNumLockEnabled or true);
            media = dmsSettings.osdMediaPlaybackEnabled or false;
            media_volume = dmsSettings.osdMediaVolumeEnabled or true;
            nightlight = true;
            power_profile = dmsSettings.osdPowerProfileEnabled or false;
            privacy = true;
            volume = (dmsSettings.osdVolumeEnabled or true) || (dmsSettings.osdMicVolumeEnabled or true);
            volume_input = (dmsSettings.osdMicMuteEnabled or true) || (dmsSettings.osdMicVolumeEnabled or true);
            volume_output = dmsSettings.osdVolumeEnabled or true;
            wifi = dmsSettings.osdAirplaneModeEnabled or true;
          };
        };

        plugins = {
          auto_update = "none";
          source = [
            {
              name = "official";
              kind = "path";
              location = "${inputs.noctalia-plugins}";
              enabled = true;
            }
            {
              name = "community";
              kind = "git";
              location = "https://github.com/noctalia-dev/community-plugins";
              enabled = true;
            }
          ];
          enabled = [
            "noctalia/kaomoji"
            "noctalia/lyrics"
            "noctalia/mpvpaper"
            "noctalia/notes"
            "noctalia/screen_recorder"
            "noctalia/timer"
            "noctalia/translator"
            "noctalia/wallhaven"
            "noctalia/world_clock"
          ]
          ++ lib.optionals (config.programs.umbriel.enable or false) [
            "noctalia/umbriel-companion"
            "barrulus/umbriel-shaders"
          ];
        };

        shell = {
          font_family = (import ../../../modules/theme-assets.nix { inherit pkgs; }).fonts.sansSerif.name;
          corner_radius_scale = (4.0 / 3.0) * dmsShapeScale;
          time_format = "{:${timeFmt}}";
          date_format = dateFmt;
          clipboard_enabled = true;
          clipboard_auto_paste =
            if (dmsSettings.clipboardClickToPaste or false) || (dmsSettings.clipboardEnterToPaste or false) then
              "auto"
            else
              "off";
          external_ip_enabled = true;
          screen_time_enabled = dmsSettings.wellbeingEnabled or true;
          niri_overview_type_to_launch_enabled = dmsSettings.niriOverviewOverlayEnabled or true;
          niri_overview_close_on_launch_enabled = dmsSettings.closeNiriOverviewOnWindowFocus or true;
          umbriel_overview_type_to_launch_enabled = dmsSettings.niriOverviewOverlayEnabled or true;
          umbriel_overview_close_on_launch_enabled = dmsSettings.closeNiriOverviewOnWindowFocus or true;
          umbriel_audio_provider_enabled = dmsSettings.audioVisualizerEnabled or true;
          popup_borders = dmsSettings.blurBorderEnabled or false;
          card_borders = false;

          animation = {
            enabled = animRate > 0.0;
            # Noctalia divides its 200 ms base by speed; DMS animates for 250 ms × animRate (users/programs/dms.nix).
            speed = if animRate > 0.0 then 200.0 / (250.0 * animRate) else 0.0;
          };

          shadow = {
            alpha = (dmsSettings.m3ElevationOpacity or 30) / 100.0;
            direction = if (dmsSettings.m3ElevationLightDirection or "top") == "bottom" then "up" else "down";
          };

          panel = {
            transparency_mode =
              if popupOpacity >= 0.95 then
                "solid"
              else if popupOpacity >= 0.75 then
                "soft"
              else
                "glass";
            borders = dmsSettings.blurBorderEnabled or false;
            shadow = dmsSettings.popoutElevationEnabled or true;
            floating_offset =
              if dmsBar.popupGapsAuto or true then lib.max 4 dmsEdgeSpacing else dmsBar.popupGapsManual or 4;
          };

          launcher = {
            compact = (dmsSettings.dankLauncherV2Size or "compact") == "compact";
            width =
              {
                compact = 560;
                medium = 720;
                large = 880;
              }
              .${dmsSettings.dankLauncherV2Size or "medium"};
            show_icons = dmsSettings.dankLauncherV2ShowAppIcons or true;
            show_app_actions = true;
            fetch_exchange_rates = true;
            track_usage = dmsSettings.launcherHistoryEnabled or true;
            sort_by_usage = !(dmsSettings.sortAppsAlphabetically or false);
            providers.session = {
              global = false;
              prefix = dmsSettings.builtInPluginSettings.dms_power.trigger or "session";
            };
          };

          mpris.blacklist = dmsSettings.mediaExcludePlayers or [ ];

          screen_corners = {
            enabled = dmsSettings.screenCornersEnabled or false;
            size = dmsSettings.screenCornerRadius or 23;
          };

          session.grid = dmsSettings.powerMenuGridLayout or false;

          screenshot = {
            save_to_file = dmsSettings.screenshotSaveFile or true;
            copy_to_clipboard = dmsSettings.screenshotClipboard or true;
            format = dmsSettings.screenshotFormat or "png";
            quality = dmsSettings.screenshotQuality or 90;
            show_cursor = dmsSettings.screenshotCursor or false;
            annotate = dmsSettings.screenshotAnnotate or false;
          };
        };

        theme = {
          mode = config.stylix.polarity;
          source =
            {
              custom = "custom";
              dynamic = "wallpaper";
              generic = "builtin";
            }
            .${dmsSettings.currentThemeCategory or "custom"};
          custom_palette = "yimoka";
          wallpaper_scheme =
            {
              scheme-vibrant = "vibrant";
              scheme-tonal-spot = "m3-tonal-spot";
              scheme-content = "m3-content";
              scheme-fruit-salad = "m3-fruit-salad";
              scheme-rainbow = "m3-rainbow";
              scheme-monochrome = "m3-monochrome";
              scheme-expressive = "vibrant";
              scheme-neutral = "muted";
              scheme-fidelity = "faithful";
            }
            .${dmsSettings.matugenScheme or "scheme-vibrant"};
          sync_color_scheme = dmsSettings.syncModeWithPortal or true;
        };

        wallpaper = {
          fill_mode =
            {
              Fill = "crop";
              Fit = "fit";
              Center = "center";
              Stretch = "stretch";
              Tile = "repeat";
            }
            .${dmsSettings.wallpaperFillMode or "Fill"};
          fill_color = dmsTheme.background;
          default.path = "${config.stylix.image}";
        };

        weather = {
          enabled = dmsSettings.weatherEnabled or true;
          unit = if dmsSettings.useFahrenheit or false then "imperial" else "metric";
        };

        widget = {
          taskbar = workspaceStyle // {
            type = "taskbar";
            group_by_workspace = true;
            # Deliberate divergence: DMS draws a pill per workspace.
            workspace_group_capsule = false;
            workspace_label_placement = "inside";
            hide_empty_workspaces = workspaceSwitcher.showOccupiedWorkspacesOnly or false;
            show_workspace_label = showWorkspaceLabels;
            # DMS groups same-app windows when unset.
            group_single_icon_per_app = workspaceSwitcher.groupWorkspaceApps or true;
          };
          workspaces = workspaceStyle // {
            type = "workspaces";
            hide_when_empty = workspaceSwitcher.showOccupiedWorkspacesOnly or false;
            show_labels = showWorkspaceLabels;
          };
          active_window = {
            type = "active_window";
            display = if focusedWindow.focusedWindowShowIcon or true then "icon_and_text" else "text_only";
            icon_size = 16;
            min_length = 0;
            max_length = roundInt (
              (dmsTextPx * 18.0 * ((focusedWindow.focusedWindowSize or 1) + 1) - 2.0 * dmsPillPad) / barScale
            );
            show_empty_label = false;
            title_scroll = "none";
          };
          battery = {
            type = "battery";
            display_mode = if (batteryWidget.batteryStyle or "solid") == "icon" then "glyph" else "graphic";
            show_label = batteryWidget.showBatteryPercent or true;
          };
          bluetooth = {
            type = "bluetooth";
            hide_when_adapter_off = true;
            show_label = false;
            actions.left = "panel-toggle control-center";
          };
          brightness = {
            type = "brightness";
            show_label = controlCenter.showBrightnessPercent or false;
            actions.left = "panel-toggle control-center";
          };
          clock = {
            type = "clock";
            format =
              if clockWidget.clockCompactMode or false then
                "{:${timeFmt}}"
              else if (clockWidget.clockDateOrder or "timeFirst") == "dateFirst" then
                "{:${dateFmt} • ${timeFmt}}"
              else
                "{:${timeFmt} • ${dateFmt}}";
            anchor = (dmsSettings.centeringMode or "index") != "geometric";
          };
          input_volume = {
            type = "volume";
            device = "input";
            show_label = controlCenter.showMicPercent or false;
            actions.left = "panel-toggle control-center";
          };
          media = {
            type = "media";
            art_size = 16;
            hide_album_art = !(musicWidget.mediaShowCoverArt or true);
            hide_when_no_media = true;
            min_length = 0;
            max_length =
              let
                textMax =
                  {
                    "0" = 0.0;
                    "1" = 120.0;
                    "2" = 180.0;
                    "3" = 240.0;
                  }
                  .${toString (musicWidget.mediaSize or 1)};
              in
              roundInt ((textMax + (if musicWidget.mediaShowCoverArt or true then 20.0 else 0.0)) / barScale);
            title_scroll = if dmsSettings.scrollTitleEnabled or true then "always" else "none";
          };
          network = {
            type = "network";
            show_label = false;
            vpn_status = if controlCenter.showVpnIcon or true then "both" else "hidden";
            actions.left = "panel-toggle control-center";
          };
          output_volume = {
            type = "volume";
            device = "output";
            show_label = controlCenter.showAudioPercent or false;
            actions.left = "panel-toggle control-center";
          };
          privacy = {
            type = "privacy";
            actions.left = "panel-toggle control-center";
          };
          spacer = {
            type = "spacer";
            capsule = false;
            length = roundInt (((dmsWidgetOrEmpty "spacer").size or 20) / barScale);
          };
        };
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
