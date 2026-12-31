{
  lib,
  pkgs,
  config,
  osConfig,
  inputs,
  theme,
  ...
}:

let
  inherit (config.desktop) hdr mouse;
  inherit (config.host) barScreenPreferences;
  xwaylandPrimary =
    if barScreenPreferences == [ ] || lib.elem "all" barScreenPreferences then
      null
    else
      lib.head barScreenPreferences;
  animation = config.desktop.animation;
  dmsTheme = (import ./dms/theme.nix { inherit theme; }).dark;
  withAlpha = alpha: hex: "${hex}${alpha}";
  opaque = withAlpha "ff";
  themeAssets = import ../../modules/theme-assets.nix { inherit pkgs; };
  common = import ../../modules/desktop/scrolling.nix { inherit themeAssets; };
  keyboard = import ../../modules/keyboard/profiles.nix;
  keyboardProfiles = map (name: keyboard.profiles.${name}) (keyboard.order config.desktop.keyboard);
in
{
  imports = [
    inputs.umbriel.homeModules.default
  ];

  config = {
    xdg.enable = true;

    programs.umbriel = {
      enable = true;
      inherit (osConfig.programs.umbriel) package;

      settings = {
        general = {
          mod_key = "Super";
          xwayland = true;
          show_cheatsheet = false;
          attach_modal_dialogs = true;
        }
        // lib.optionalAttrs (xwaylandPrimary != null) {
          xwayland_primary_output = xwaylandPrimary;
        };

        inherit (common) environment;

        output = builtins.listToAttrs (
          map (
            m:
            let
              hdrOn = hdr && m.hdr;
            in
            {
              name = common.outputName m;
              value = {
                inherit (m) scale transform;
                vrr = if m.vrr then "always" else "disabled";
                hdr = if hdrOn then m.hdrMode else "off";
              }
              // lib.optionalAttrs (m.mode != null) {
                inherit (m) mode;
              }
              // lib.optionalAttrs (m.position != null) {
                position = [
                  m.position.x
                  m.position.y
                ];
              }
              // lib.optionalAttrs (hdrOn && m.hdrReferenceLuminance != null) {
                sdr_white = m.hdrReferenceLuminance;
              }
              // lib.optionalAttrs (xwaylandPrimary != null && m.connector == xwaylandPrimary) {
                focus_at_startup = true;
              };
            }
          ) config.desktop.monitors
        );

        layout = {
          mode = "scrolling";
          inherit (common) gap struts;
          extent_presets = common.presetWidths;
          scrolling = {
            default_extent_fraction = common.defaultWidth;
            center_focused = common.centerFocused;
            center_underfull_strip = common.centerSingleColumn;
          };
        };

        appearance = {
          prefer_no_csd = true;
          border_width = 1;
          outer_border_width = 0;
          corner_radius = common.cornerRadius;
          blur = {
            enabled = true;
            optimized = true;
            passes = 2;
            radius = 3;
          };
          shadow = {
            enabled = true;
            inherit (common.shadow) softness;
            offset_x = common.shadow.offset.x;
            offset_y = common.shadow.offset.y;
          };
        };

        colors = {
          background = opaque dmsTheme.background;
          text_primary = opaque dmsTheme.surfaceText;
          text_muted = opaque dmsTheme.outlineVariant;
          accent_primary = opaque dmsTheme.primary;
          accent_secondary = opaque dmsTheme.secondary;
          warning = opaque dmsTheme.warning;
          error = opaque dmsTheme.error;
          insert_hint = withAlpha "80" dmsTheme.primary;
          backdrop = opaque dmsTheme.background;
          shadow = opaque dmsTheme.background;
          border = {
            focused = opaque dmsTheme.primary;
            unfocused = opaque dmsTheme.outline;
            outer = opaque dmsTheme.surfaceContainer;
          };
          overview = {
            background_tint = withAlpha "80" dmsTheme.background;
            workspace_background = withAlpha "88" dmsTheme.surfaceContainer;
            badge = opaque dmsTheme.primary;
          };
          tab_bar = {
            background = opaque dmsTheme.surfaceContainer;
            text = opaque dmsTheme.outlineVariant;
            active = opaque dmsTheme.primary;
            active_text = opaque dmsTheme.primaryText;
            active_unfocused = opaque dmsTheme.outline;
            active_unfocused_text = opaque dmsTheme.surfaceText;
            urgent = opaque dmsTheme.error;
            urgent_text = opaque dmsTheme.primaryText;
          };
          title_bar = {
            background = opaque dmsTheme.surfaceContainer;
            background_unfocused = opaque dmsTheme.surface;
            text = opaque dmsTheme.surfaceText;
            text_unfocused = opaque dmsTheme.outlineVariant;
            close = opaque dmsTheme.error;
            close_glyph = opaque dmsTheme.primaryText;
            close_glyph_hover = opaque dmsTheme.primaryText;
            maximize = opaque dmsTheme.primary;
            maximize_glyph = opaque dmsTheme.primaryText;
            maximize_glyph_hover = opaque dmsTheme.primaryText;
            minimize = opaque dmsTheme.secondary;
            minimize_glyph = opaque dmsTheme.primaryText;
            minimize_glyph_hover = opaque dmsTheme.primaryText;
          };
        };

        animation = {
          inherit (animation) enabled;
          duration_ms = animation.scaleMs animation.baseMs;
          # Noctalia animates its own layer surfaces; compositor layer animations cause double-animation glitches.
          layers.enabled = false;
        };

        input = {
          keyboard = {
            layout = lib.concatMapStringsSep "," (profile: profile.layout) keyboardProfiles;
            variant = lib.concatMapStringsSep "," (profile: profile.variant) keyboardProfiles;
            numlock_toggle = true;
          };
          mouse = {
            accel_profile = mouse.accelProfile;
            sensitivity = mouse.accelSpeed;
            scroll_factor = mouse.scrollFactor;
            natural_scroll = mouse.naturalScrolling;
            left_handed = mouse.leftHanded;
          };
          touchpad = {
            tap = true;
            natural_scroll = true;
            scroll_factor = mouse.scrollFactor;
            left_handed = mouse.leftHanded;
          };
          focus = {
            follows_mouse = "sloppy";
          };
          cursor = {
            theme = themeAssets.cursor.name;
            inherit (themeAssets.cursor) size;
            follows_focus = true;
          };
        };

        window_rule = [
          {
            blur = true;
          }
          {
            match.is_scratchpad = true;
            border_color_focused = opaque dmsTheme.tertiary;
            border_color_unfocused = opaque dmsTheme.tertiaryContainer;
          }
          {
            match.app_id = "^dev.noctalia.Noctalia$";
            default_floating = true;
            default_floating_size_px = {
              width = 1020;
              height = 900;
            };
          }
          {
            match.app_id = "^dev.noctalia.UmbrielSharePicker$";
            default_floating = true;
            default_floating_size_px = {
              width = 800;
              height = 600;
            };
          }
          {
            match.app_id = "^dev.noctalia.UmbrielShortcuts$";
            default_floating = true;
            default_floating_size_px = {
              width = 940;
              height = 640;
            };
          }
          {
            match.title = "[Pp]icture[- ][Ii]n[- ][Pp]icture";
            default_floating = true;
            default_maximize = false;
            default_position = {
              x = 20;
              y = 20;
              anchor = "bottom_right";
            };
          }
        ];

        layer_rule = [
          {
            match.namespace = ''^noctalia-(bar-[^"]+|notification|dock|panel|attached-panel|osd|window-switcher|desktop-widget-[^"]*)$'';
            blur = true;
            blur_ignore_alpha = 0.4;
            blur_popups = true;
          }
          {
            match.namespace = "^noctalia-(notification|dock|panel|attached-panel|osd|window-switcher)$";
            blur_optimized = false;
          }
        ];

        keybinds = (import ../../modules/desktop/keybinds { inherit lib; }).getUmbrielBinds {
          inherit (config.host) desktopShell;
          inherit hdr;
          inherit (themeAssets) terminalCommand;
        };
      };
    };
  };
}
