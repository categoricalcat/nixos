# Yimoka custom v2 palette for Noctalia (derived from DMS M3 roles + base16 SSOT).
{ dmsTheme, c }:

{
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
}
