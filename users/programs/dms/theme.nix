# Yimoka color roles for DMS; Noctalia derives its palette from these.
let
  c = name: "#${(import ../../../modules/theme.nix).${name}}";
in
{
  dark = {
    name = "Yimoka Dark";
    primary = c "base0D";
    primaryText = c "base00";
    primaryContainer = c "base02";
    secondary = c "base0E";
    secondaryContainer = c "base02";
    tertiary = c "base0C";
    tertiaryContainer = c "base02";
    surface = c "base00";
    surfaceText = c "base05";
    surfaceVariant = c "base01";
    surfaceVariantText = c "base05";
    surfaceTint = c "base0D";
    background = c "base00";
    backgroundText = c "base05";
    outline = c "base03";
    outlineVariant = c "base04";
    surfaceContainerLowest = c "base00";
    surfaceContainerLow = c "base01";
    surfaceContainer = c "base01";
    surfaceContainerHigh = c "base02";
    surfaceContainerHighest = c "base03";
    surfaceBright = c "base03";
    surfaceDim = c "base00";
    error = c "base08";
    warning = c "base0A";
    success = c "base0B";
    info = c "base0D";
    matugen_type = "scheme-expressive";
  };
}
