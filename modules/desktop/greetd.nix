{
  config,
  lib,
  pkgs,
  ...
}:

let
  # Same launchers as each compositor's wayland-sessions entry.
  sessionCommands = {
    niri = lib.getExe' config.programs.niri.package "niri-session";
    umbriel = lib.getExe' config.programs.umbriel.package "start-umbriel";
  };
in
{
  assertions = [
    {
      assertion = config.desktop.autologinUser == null || sessionCommands ? ${config.desktop.environment};
      message = "desktop.autologinUser starts the compositor session through greetd; it requires desktop.environment = ${
        lib.concatMapStringsSep " or " builtins.toJSON (lib.attrNames sessionCommands)
      }.";
    }
  ];

  services.greetd = {
    enable = true;
    settings = {
      default_session = {
        # Customized tuigreet command
        command =
          let
            sessions = "${config.services.displayManager.sessionData.desktops}/share";
            # tuigreet only takes ANSI names, not hex. Stylix console.colors
            # maps yimoka teal (base0D) to blue/lightblue, not cyan (base0C indigo).
            teal = "blue";
            tealBright = "lightblue";
            themeString = lib.concatStringsSep ";" [
              "border=${teal}"
              "text=white"
              "prompt=${teal}"
              "time=${teal}"
              "action=${teal}"
              "button=${tealBright}"
              "container=black"
              "input=${teal}"
              "greet=${teal}"
              "title=${teal}"
            ];
          in
          lib.concatStringsSep " " [
            (lib.getExe pkgs.tuigreet)
            "--time"
            "--asterisks"
            "--user-menu"
            "--sessions ${sessions}/wayland-sessions"
            "--xsessions ${sessions}/xsessions"
            "--greeting ${lib.escapeShellArg config.desktop.greeting}"
            "--theme ${lib.escapeShellArg themeString}"
            "--remember"
            "--remember-session"
            "--container-padding 2"
            "--window-padding 1"
            "--power-shutdown 'systemctl poweroff'"
            "--power-reboot 'systemctl reboot'"
          ];
        user = "greeter";
      };
    }
    // lib.optionalAttrs (config.desktop.autologinUser != null) {
      initial_session = {
        command = sessionCommands.${config.desktop.environment};
        user = config.desktop.autologinUser;
      };
    };
  };

  # Ensure tuigreet has the necessary cache directory permissions and runs smoothly
  systemd.services.greetd.serviceConfig = lib.mkMerge [
    {
      StandardInput = "tty";
      StandardOutput = "tty";
      StandardError = "journal"; # Without this, errors will spam on screen
      TTYReset = true;
      TTYVHangup = true;
      TTYVTDisallocate = true;
      CacheDirectory = "tuigreet";
    }
    (lib.mkIf (config.desktop.autologinUser != null) {
      # Autologin launches the graphical compositor directly instead of tuigreet;
      # bypass systemd's Type=idle hold so it doesn't stall behind multi-user daemons.
      Type = lib.mkForce "simple";
    })
  ];
}
