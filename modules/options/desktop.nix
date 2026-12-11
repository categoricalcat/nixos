{ lib, config, ... }:

{
  options.desktop = {
    monitors = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "Monitor name (e.g. eDP-1) or make/model string.";
            };
            scale = lib.mkOption {
              type = lib.types.float;
              default = 1.0;
              description = "Monitor scale";
            };
            mode = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Monitor mode (e.g. 2880x1800@60)";
            };
            position = lib.mkOption {
              type = lib.types.nullOr (
                lib.types.submodule {
                  options = {
                    x = lib.mkOption { type = lib.types.int; };
                    y = lib.mkOption { type = lib.types.int; };
                  };
                }
              );
              default = null;
              description = "Monitor position x and y";
            };
            transform = lib.mkOption {
              type = lib.types.enum [
                "normal"
                "90"
                "180"
                "270"
                "flipped"
                "flipped-90"
                "flipped-180"
                "flipped-270"
              ];
              default = "normal";
              description = "Monitor transform";
            };
            connector = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "DRM connector name (e.g. DP-1, HDMI-A-1) for compositors that match on connector.";
            };
            vrr = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Enable variable refresh rate (VRR / Adaptive Sync / FreeSync / G-Sync)";
            };
            hdr = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Enable High Dynamic Range (HDR)";
            };
            hdrMinLum = lib.mkOption {
              type = lib.types.nullOr (lib.types.either lib.types.float lib.types.int);
              default = null;
              description = "Mastering display minimum luminance in cd/m²";
            };
            hdrMaxLum = lib.mkOption {
              type = lib.types.nullOr (lib.types.either lib.types.float lib.types.int);
              default = null;
              description = "Mastering display peak luminance in cd/m²";
            };
            hdrMaxAvgLum = lib.mkOption {
              type = lib.types.nullOr (lib.types.either lib.types.float lib.types.int);
              default = null;
              description = "Max frame-average light level in cd/m²";
            };
            hdrForce = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Force HDR even if EDID does not advertise BT.2020/PQ";
            };
            hdrMode = lib.mkOption {
              type = lib.types.enum [
                "on"
                "auto"
              ];
              default = "on";
              description = "niri HDR mode. on keeps the output in HDR. auto switches to HDR only while a fullscreen HDR client is showing.";
            };
            hdrReferenceLuminance = lib.mkOption {
              type = lib.types.nullOr (lib.types.either lib.types.float lib.types.int);
              default = null;
              description = "SDR white luminance in cd/m² while the output is HDR. null uses niri's default of 203.";
            };
          };
        }
      );
      default = [ ];
      description = ''
        Monitor list. Used for dash-to-panel and niri outputs.

        useful:
        dconf read /org/gnome/shell/extensions/dash-to-panel/panel-sizes
        awk -F'[<>]' '/<vendor>/{v=$3} /<product>/{print "\"" v "-" $3 "\""}' ~/.config/monitors.xml | sort -u
      '';
    };

    hdr = lib.mkEnableOption "HDR on the active compositor";

    keyboard = lib.mkOption {
      type = lib.types.enum [
        "us"
        "br"
      ];
      default = "us";
      description = "Keyboard layout profile";
    };

    animationRate = lib.mkOption {
      type = lib.types.float;
      default = 0.5;
      description = "global animation rate";
    };

    animation = lib.mkOption {
      type = lib.types.raw;
      readOnly = true;
      internal = true;
      default =
        let
          rate = config.desktop.animationRate;
          enabled = rate > 0.0;
        in
        {
          inherit enabled;
          # Shells animate for baseMs at rate 1.0; every consumer scales from this one value.
          baseMs = 250;
          scaleMs = ms: if enabled then lib.max 1 (builtins.floor (ms * rate)) else 0;
          # Compositors that take a multiplier (niri) instead of a duration.
          slowdown = if enabled then rate else 1.0;
        };
      description = "Derived animation helpers (enabled, baseMs, scaleMs, slowdown); the only place animationRate is interpreted.";
    };

    mouse = {
      accelProfile = lib.mkOption {
        type = lib.types.enum [
          "flat"
          "adaptive"
        ];
        default = "flat";
        description = "Global mouse acceleration profile";
      };

      accelSpeed = lib.mkOption {
        type = lib.types.either lib.types.float lib.types.int;
        default = 0.0;
        description = "Global mouse acceleration speed (-1.0 to 1.0)";
      };

      scrollFactor = lib.mkOption {
        type = lib.types.either lib.types.float lib.types.int;
        default = 1.0;
        description = "Global mouse scroll factor multiplier (0.1 to 10.0)";
      };

      naturalScrolling = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Invert mouse scroll direction";
      };

      middleEmulation = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Emulate middle mouse button by clicking left and right buttons simultaneously";
      };

      leftHanded = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Left-handed mode (swap left and right buttons)";
      };
    };
  };
}
