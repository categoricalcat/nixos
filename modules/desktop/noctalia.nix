{
  config,
  lib,
  pkgs,
  ...
}:

{
  config = lib.mkIf (config.desktop.shell == "noctalia") {
    home-manager.users.yi = {
      imports = [
        ../../users/programs/noctalia
      ];

      programs.noctalia.settings.lockscreen.lock_before_suspend =
        config.systemd.targets.sleep.enable or false;
    };

    services = {
      accounts-daemon.enable = true;
      upower.enable = true;
    };

    # Required at runtime for Noctalia's freedesktop notification/OSD sounds.
    xdg.sounds.enable = true;

    # Noctalia provides the session polkit agent; concurrent agents race for prompts.
    systemd.user.services.polkit-gnome-agent.enable = false;

    environment.systemPackages = [
      pkgs.brightnessctl
    ];
  };
}
