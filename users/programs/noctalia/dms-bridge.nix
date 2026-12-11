# Non-bar DMS settings mapped onto Noctalia (dock, notifications, OSD, shell, theme, wallpaper, weather).
{
  lib,
  dmsSettings,
  dmsBar,
  dmsTheme,
  dmsEdgeSpacing,
  cornerRadiusScale,
  edgeName,
  timeFmt,
  dateFmt,
  animation,
  fontFamily,
  polarity,
  wallpaperPath,
}:

let
  clamp =
    lo: hi: x:
    lib.min hi (lib.max lo x);
  dmsDock = lib.head dmsSettings.dockConfigs;
  popupOpacity = (dmsSettings.popupTransparency or 1.0) * 1.0;
in
{
  accessibility.font_scale = (dmsSettings.fontScale or 1.0) * 1.0;

  audio = {
    enable_overdrive = false;
    enable_sounds = dmsSettings.soundsEnabled or true;
    enable_notification_sounds = dmsSettings.soundNewNotification or true;
    enable_volume_sounds = dmsSettings.soundVolumeChanged or true;
    enable_power_sounds = dmsSettings.soundPluggedIn or true;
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

  shell = {
    font_family = fontFamily;
    corner_radius_scale = cornerRadiusScale;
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
      inherit (animation) enabled;
      # Noctalia divides its 200 ms base by speed and validates speed in [0.1, 4.0] (ranges.h:kAnimationSpeedRange).
      speed =
        if animation.enabled then clamp 0.1 4.0 (200.0 / animation.scaleMs animation.baseMs) else 1.0;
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
    mode = polarity;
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
    default.path = wallpaperPath;
  };

  weather = {
    enabled = dmsSettings.weatherEnabled or true;
    unit = if dmsSettings.useFahrenheit or false then "imperial" else "metric";
  };
}
