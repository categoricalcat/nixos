{
  pkgs,
  lib,
  config,
  ...
}:

{
  config = lib.mkIf (config.desktop.environment == "gnome") (
    let
      extensions = import ./extensions.nix { inherit pkgs; };
    in
    {
      services = {
        xserver.enable = true;

        desktopManager = {
          gnome = {
            enable = true;
          };
        };

        gnome = {
          core-apps.enable = false;
          core-developer-tools.enable = false;
          games.enable = false;
        };

        geoclue2 = {
          enable = true;
          appConfig."gnome-shell" = {
            isAllowed = true;
            isSystem = true;
            users = [ (toString config.users.users.yi.uid) ];
          };
          appConfig."org.gnome.Weather" = {
            isAllowed = true;
            isSystem = true;
            users = [ (toString config.users.users.yi.uid) ];
          };
        };

        input-remapper = {
          enable = false;
        };
      };

      systemd.user.services."org.freedesktop.IBus.session.GNOME".enable = false;

      environment.gnome.excludePackages = [
        pkgs.gnome-tour
        pkgs.gnome-user-docs
        pkgs.nautilus
      ];

      home-manager.sharedModules = [ ./home.nix ];

      environment.systemPackages = [
        pkgs.dconf2nix
        pkgs.dconf-editor

        pkgs.loupe
        pkgs.showtime
        pkgs.snapshot
        pkgs.decibels
        pkgs.gnome-weather
        pkgs.gnome-calendar
        pkgs.gnome-calculator
        pkgs.gnome-disk-utility
        pkgs.gnome-system-monitor
      ]
      ++ extensions;
    }
  );
}
