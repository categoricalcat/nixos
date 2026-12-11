# Layout and session values the scrolling compositors (Niri, Umbriel) share.
{ themeAssets }:

{
  outputName = m: if m.connector != null then m.connector else m.name;
  gap = 6;
  struts = {
    left = 16;
    right = 32;
  };
  presetWidths = [
    0.33333
    0.5
    0.66667
    1.0
  ];
  defaultWidth = 0.5;
  centerFocused = "never";
  centerSingleColumn = true;
  cornerRadius = 6;
  shadow = {
    softness = 30;
    offset = {
      x = 0;
      y = 5;
    };
  };

  environment = {
    QT_QPA_PLATFORM = "wayland";
    ELECTRON_OZONE_PLATFORM_HINT = "auto";
    QT_QPA_PLATFORMTHEME = "qt6ct";
    QT_QPA_PLATFORMTHEME_QT6 = "qt6ct";
    TERMINAL = themeAssets.terminalCommand;
  };
}
