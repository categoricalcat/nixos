{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  canSleep = config.systemd.targets.sleep.enable or false;
in
{
  imports = [
    inputs.luciole.nixosModules.default
  ];

  config = lib.mkIf (config.desktop.shell == "noctalia") {
    programs.luciole.enable = true;

    home-manager.users.yi = {
      imports = [
        ../../users/programs/noctalia
      ];

      programs.noctalia.settings = {
        lockscreen.lock_before_suspend = canSleep;
        shell.session = {
          actions =
            lib.imap1
              (
                idx: spec:
                {
                  command = "";
                  countdown_seconds = 0.0;
                  enabled = true;
                  glyph = "";
                  label = "";
                  shortcut = toString idx;
                  variant = "default";
                }
                // spec
              )
              (
                [
                  { action = "reboot"; }
                  { action = "logout"; }
                  {
                    action = "shutdown";
                    variant = "destructive";
                  }
                  { action = "lock"; }
                ]
                ++ lib.optionals canSleep [
                  { action = "lock_and_suspend"; }
                  {
                    action = "command";
                    label = "Hibernate";
                    glyph = "hibernate";
                    command = "systemctl hibernate";
                  }
                ]
                ++ [
                  {
                    action = "command";
                    label = "Restart Shell";
                    glyph = "refresh";
                    command = "systemctl --user restart noctalia.service";
                  }
                ]
              );
        };
      };
    };

    networking.networkmanager.enable = lib.mkDefault true;

    hardware = {
      bluetooth.enable = lib.mkDefault true;
      i2c.enable = true;
    };
    users.users.yi.extraGroups = [ "i2c" ];

    services = {
      accounts-daemon.enable = true;
      upower.enable = true;
      power-profiles-daemon.enable = lib.mkIf (
        !config.services.tlp.enable && !config.services.tuned.enable
      ) (lib.mkDefault true);
    };

    # Required at runtime for Noctalia's freedesktop notification/OSD sounds.
    xdg = {
      sounds.enable = true;
      mime.defaultApplications."inode/directory" = "dev.noctalia.luciole.desktop";
      portal = {
        extraPortals = [ config.programs.luciole.package ];
        # xdg-desktop-portal-umbriel already prefers luciole; set common and niri to match.
        config = lib.genAttrs [ "common" "niri" ] (_: {
          "org.freedesktop.impl.portal.FileChooser" = [
            "luciole"
            "gtk"
          ];
        });
      };
    };

    # Noctalia provides the session polkit agent; concurrent agents race for prompts.
    systemd.user.services.polkit-gnome-agent.enable = false;

    environment.systemPackages = [
      pkgs.brightnessctl
    ];
  };
}
