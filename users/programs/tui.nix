{
  pkgs,
  config,
  lib,
  theme,
  ...
}:
let
  colors = theme;
  starshipColorKeys = [
    "base03"
    "base08"
    "base09"
    "base0A"
    "base0B"
    "base0D"
    "base0E"
  ];
  starshipToml = builtins.replaceStrings (map (k: "@${k}@") starshipColorKeys) (map (
    k: colors.${k}
  ) starshipColorKeys) (builtins.readFile ../assets/dotfiles/starship.toml);
in
{
  config = {
    # Binary kept for manual `mcfly search`; no shell init, no binds.
    home.packages = [ pkgs.mcfly ];

    programs = {
      atuin = {
        enable = true;
        package = pkgs.atuin;
      };

      scmpuff = {
        enable = true;
        package = pkgs.scmpuff;
      };

      yazi = {
        enable = true;
        package = pkgs.yazi;
      };

      broot = {
        enable = true;
        package = pkgs.broot;
      };

      lazygit = {
        enable = true;
        package = pkgs.lazygit;
        settings = {
          git = {
            diffRenderers = [
              {
                command = "${lib.getExe pkgs.delta} --dark --paging=never --diff-so-fancy";
                colorArg = "always";
              }
            ];
          };
        };
      };

      gitui = {
        enable = true;
        package = pkgs.gitui;
      };

      bottom = {
        enable = true;
        package = pkgs.bottom;
      };

      zellij =
        let
          themeAssets = import ../../modules/theme-assets.nix { inherit pkgs; };
          terminalOpacity = config.stylix.opacity.terminal or themeAssets.terminalOpacity;
          hex = name: "#${colors.${name}}";
        in
        {
          enable = true;
          package = pkgs.zellij;
          settings = lib.mkMerge [
            # Stylix writes themes/stylix.kdl under the "default" block name.
            (lib.mkIf (config.stylix.enable or false) { theme = "default"; })
            {
              on_force_close = "quit";
              explicit_theme_hue = "dark";
              default_mode = "locked";
              keybinds._props.preset = "unlock-first";
              # Alt+f/n/p/h/l belong to the shell's Emacs keymap, not to Zellij.
              keybinds._props.secondary = "Ctrl Alt";
              show_startup_tips = false;
              show_release_notes = false;
              pane_frames = false;
              ui.pane_frames.hide_session_name = true;
              serialize_pane_viewport = true;

              terminal = {
                font = themeAssets.fonts.monospace.name;
                font_size = themeAssets.fonts.sizes.terminal;
                opacity = terminalOpacity;
                padding = 2;
                theme = {
                  foreground = hex "base05";
                  background = hex "base00";
                  cursor = hex "base05";
                  black = hex "base00";
                  red = hex "base08";
                  green = hex "base0B";
                  yellow = hex "base0A";
                  blue = hex "base0D";
                  magenta = hex "base0E";
                  cyan = hex "base0C";
                  white = hex "base05";
                  bright_black = hex "base03";
                  bright_red = hex "base08";
                  bright_green = hex "base0B";
                  bright_yellow = hex "base0A";
                  bright_blue = hex "base0D";
                  bright_magenta = hex "base0E";
                  bright_cyan = hex "base0C";
                  bright_white = hex "base07";
                };
              };

              attention.track_commands = true;
            }
          ];
        };

      btop = {
        enable = true;
        package =
          if (pkgs.stdenv.hostPlatform.isLinux && pkgs.stdenv.hostPlatform.isx86_64) then
            pkgs.btop.override { rocmSupport = true; }
          else
            pkgs.btop;
        settings = {
          update_ms = 300;
        };
      };

      tmux = {
        enable = true;
        package = pkgs.tmux;
      };

      fzf = {
        enable = true;
        package = pkgs.fzf;
        defaultCommand = "${lib.getExe pkgs.fd} --type f";
        defaultOptions = [
          "--height=40%"
          "--layout=reverse"
          "--border"
        ];
        # Keep Ctrl-R free for atuin.
        historyWidget.command = "";
      };

      zoxide = {
        enable = true;
        package = pkgs.zoxide;
      };

      direnv = {
        enable = true;
        package = pkgs.direnv;
        nix-direnv.enable = true;
        nix-direnv.package = pkgs.nix-direnv;
        config.global.hide_env_diff = true;
      };

      starship = {
        enable = true;
        settings = fromTOML starshipToml;
      };
    };
  };
}
