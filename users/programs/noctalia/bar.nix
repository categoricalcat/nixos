# DMS bar geometry and widget definitions mapped onto Noctalia's [bar.main] and [widget.*].
{
  lib,
  dmsSettings,
  dmsBar,
  dmsShapeScale,
  barScreenPreferences,
  edgeName,
  timeFmt,
  dateFmt,
}:

let
  roundInt = x: builtins.floor (x + 0.5);
  evenInt = x: 2 * builtins.floor (x / 2.0 + 0.5);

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

  mediaMaxLength =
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
  openControlCenter = {
    actions.left = "panel-toggle control-center";
  };
in
{
  inherit dmsEdgeSpacing;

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
    bluetooth = openControlCenter // {
      type = "bluetooth";
      hide_when_adapter_off = true;
      show_label = false;
    };
    brightness = openControlCenter // {
      type = "brightness";
      show_label = controlCenter.showBrightnessPercent or false;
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
    input_volume = openControlCenter // {
      type = "volume";
      device = "input";
      show_label = controlCenter.showMicPercent or false;
    };
    media = {
      type = "tranzem/media-lyrics:now-playing";
      art_size = 16;
      audio_spectrum = dmsSettings.audioVisualizerEnabled or true;
      hide_album_art = !(musicWidget.mediaShowCoverArt or true);
      hide_when_no_media = true;
      min_length = 0;
      # tranzem/media-lyrics:now-playing constrains max_length to [40, 800].
      max_length = lib.min 800 (lib.max 40 mediaMaxLength);
      show_lyric_line = musicWidget.mediaShowLyrics or true;
      title_scroll = if dmsSettings.scrollTitleEnabled or true then "always" else "none";
    };
    network = openControlCenter // {
      type = "network";
      show_label = false;
      vpn_status = if controlCenter.showVpnIcon or true then "both" else "hidden";
    };
    output_volume = openControlCenter // {
      type = "volume";
      device = "output";
      show_label = controlCenter.showAudioPercent or false;
    };
    privacy = openControlCenter // {
      type = "privacy";
    };
    spacer = {
      type = "spacer";
      capsule = false;
      length = roundInt (((dmsWidgetOrEmpty "spacer").size or 20) / barScale);
    };
  };
}
