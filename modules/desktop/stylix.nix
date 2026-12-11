{
  pkgs,
  lib,
  config,
  ...
}:

{
  # Every desktop environment (niri, umbriel, GNOME) shares these stylix targets.
  stylix.targets = {
    gtk.enable = true;

    gnome.enable = config.desktop.environment == "gnome";
    qt = {
      enable = true;
      # Stylix defaults qt.platform to "gnome" on GNOME and "qtct" elsewhere; force qtct across all DEs.
      platform = lib.mkForce "qtct";
    };

    grub = {
      enable = true;
      useWallpaper = true;
    };

    plymouth = {
      enable = true;
      logoAnimated = true;
    };
  };

  environment = {
    sessionVariables = {
      NIXOS_OZONE_WL = "1";
      ELECTRON_OZONE_PLATFORM_HINT = "wayland";
      QT_QPA_PLATFORM = "wayland";
      QT_QPA_PLATFORMTHEME_QT6 = "qt6ct";
    };
    # Override NixOS/Stylix qt.platformTheme default ("qtct") so Qt 6 apps pick up qt6ct specifically.
    variables.QT_QPA_PLATFORMTHEME = lib.mkForce "qt6ct";
    systemPackages = [
      pkgs.qt6Packages.qt6ct
    ];
  };
}
