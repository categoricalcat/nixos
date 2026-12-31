{ config, lib, ... }:

{
  options.host = {
    desktopEnvironment = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.enum [
          "gnome"
          "umbriel"
        ]
      );
      default = null;
      description = "Desktop environment. null means headless.";
    };

    desktopShell = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.enum [
          "dms"
          "noctalia"
          "none"
        ]
      );
      default = if config.host.desktopEnvironment == "umbriel" then "dms" else null;
      description = "Desktop shell running on top of the compositor.";
    };

    barScreenPreferences = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "all" ];
      example = [ "DP-1" ];
      description = ''
        Outputs the desktop shell bar is shown on, or "all" for every output.
        When not "all", the same list limits DMS notifications, OSD, lock screen, and related overlays;
        Umbriel's XWayland primary output is the first list entry only.
      '';
    };

    vr = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Host can run VR (SteamVR/OpenXR)";
    };

    workd = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Enable workd isolated user environment on this host";
    };
  };
}
