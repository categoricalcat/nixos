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

  # Session-wide Wayland/Qt/Electron env vars live in modules/desktop/stylix.nix.
  environment = {
    TERMINAL = themeAssets.terminalCommand;
  };
}
