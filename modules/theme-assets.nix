{
  pkgs,
  ...
}:

{
  cursor = {
    package = pkgs.bibata-cursors;
    name = "Bibata-Modern-Amber-Right";
    size = 28;
  };

  icons = {
    package = pkgs.catppuccin-papirus-folders.override {
      accent = "pink";
      flavor = "mocha";
    };
    dark = "Papirus-Dark";
    light = "Papirus-Light";
  };

  terminalOpacity = 0.94;
  terminalCommand = "zellij-terminal";
  terminalDesktopId = "dev.zellij.Zellij.desktop";

  fonts =
    let
      mapleMono = {
        package = pkgs.maple-mono.NF-CN-unhinted;
        name = "Maple Mono NF CN";
      };

      emoji = {
        package = pkgs.noto-fonts-color-emoji;
        name = "Noto Color Emoji";
      };

      googleFontNames = [
        "Lexend"
        "Roboto Serif"
      ];

      googleFonts = {
        names = googleFontNames;
        package = pkgs.google-fonts.override {
          fonts = googleFontNames;
        };
      };

      serif = mapleMono;
      sansSerif = mapleMono;
      monospace = mapleMono;
    in
    {
      inherit
        mapleMono
        emoji
        googleFonts
        serif
        sansSerif
        monospace
        ;

      defaultFamilies = {
        serif = [
          serif.name
          "Noto Serif"
          "Noto Serif CJK SC"
          "Noto Serif CJK JP"
          "DejaVu Serif"
        ];
        sansSerif = [
          sansSerif.name
          "Noto Sans"
          "Noto Sans CJK SC"
          "Noto Sans CJK JP"
          "DejaVu Sans"
        ];
        monospace = [
          monospace.name
          "Noto Sans Mono"
          "DejaVu Sans Mono"
        ];
        emoji = [
          emoji.name
          "Noto Color Emoji"
        ];
      };

      packages = [
        mapleMono.package
        emoji.package
        pkgs.noto-fonts
        pkgs.noto-fonts-cjk-sans
        pkgs.noto-fonts-cjk-serif
        googleFonts.package
      ];

      sizes = {
        applications = 12;
        desktop = 12;
        popups = 12;
        terminal = 12;
      };
    };
}
