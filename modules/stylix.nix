{
  pkgs,
  inputs,
  ...
}:

let
  themeAssets = import ./theme-assets.nix { inherit inputs pkgs; };
in
{
  stylix = {
    enable = true;
    image = ./desktop/wallpaper.jpg;
    polarity = "dark";
    autoEnable = true;

    inherit (themeAssets) cursor;

    icons = themeAssets.icons // {
      enable = true;
    };

    fonts = {
      inherit (themeAssets.fonts)
        serif
        sansSerif
        monospace
        emoji
        sizes
        ;
    };

    base16Scheme = import ./theme.nix;

    opacity.terminal = themeAssets.terminalOpacity;

    targets.chromium.enable = false;
  };

  home-manager.sharedModules = [
    {
      home.pointerCursor.enable = true;
      stylix.targets.rofi.enable = false;
      # stylix still themes HM's renamed wayland.windowManager.river (now
      # river-classic), warning on every eval; no host runs river.
      stylix.targets.river.enable = false;
    }
    (
      { config, lib, ... }:
      {
        # OpenCode 2 ignores tui.json; stylix's target still only sets tui.theme.
        config = lib.mkIf (config.stylix.enable && config.stylix.targets.opencode.enable) {
          programs.opencode = {
            tui = lib.mkForce { };
            cli.theme.name = "stylix";
          };
        };
      }
    )
  ];
}
