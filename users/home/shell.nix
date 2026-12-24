{
  pkgs,
  lib,
  config,
  theme,
  ...
}:
{
  imports = [
    ../../modules/options/host.nix
    ../../modules/options/server-mode.nix
    ../../modules/options/desktop.nix
    ../programs/fastfetch.nix
    ../programs/tui.nix
  ];

  xdg.enable = true;

  home = {
    # Client terminfo follows the user to hosts without the GUI, since
    # TERM is no longer clobbered to xterm-256color. Ghostty is the fallback
    # terminal; servers still receive the client's TERM over SSH.
    packages = [
      pkgs.kitty.terminfo
      pkgs.ghostty.terminfo
    ];

    sessionVariables = lib.mkMerge [
      (lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        # Leave TERMINFO unset: ncurses stops there and ignores TERMINFO_DIRS,
        # hiding user-profile xterm-kitty/xterm-ghostty entries.
        TERMINFO_DIRS = "${config.home.profileDirectory}/share/terminfo:/run/current-system/sw/share/terminfo";
      })
      {
        EDITOR = lib.mkDefault "nvim";
        VISUAL = lib.mkDefault "nvim";
        NPM_CONFIG_PREFIX = "${config.home.homeDirectory}/.npm-global";
      }
    ];

    sessionPath = [
      "${config.home.homeDirectory}/.local/bin"
      "${config.home.homeDirectory}/.npm-global/bin"
    ];
  };

  programs = {
    home-manager.enable = true;

    fish = {
      enable = true;
      # Vendor completions load via /share/fish; skip per-package manpage scraping.
      generateCompletions = false;
    };

    zsh = {
      enable = true;
      package = pkgs.zsh;
      enableCompletion = true;
      defaultKeymap = "emacs";
      syntaxHighlighting.enable = true;

      autosuggestion = {
        enable = true;
        highlight = "fg=#${theme.base03}";
        strategy = [
          "history"
          "completion"
        ];
      };

      history = {
        # HM's default path sits in ZDOTDIR (~/.config/zsh); pin the
        # pre-migration location so history continuity is preserved.
        path = "${config.home.homeDirectory}/.zsh_history";
        size = 10000;
        save = 10000;
        ignoreDups = true;
        share = true;
      };

      setOptions = [
        "AUTO_CD"
        "AUTO_PUSHD"
        "PUSHD_IGNORE_DUPS"
      ];

      localVariables.ZSH_AUTOSUGGEST_BUFFER_MAX_SIZE = "20";

      shellGlobalAliases = {
        "..." = "../..";
        "...." = "../../..";
        "....." = "../../../..";
      };

      shellAliases = lib.mkMerge [
        {
          ".." = "cd ..";
          grep = "grep --color=auto";
          zshrc = "source $ZDOTDIR/.zshrc";
          query = "~/the.files/query.sh";
          nix-dr = "nh os build .";
          gen-commit = "~/the.files/git-commit-msg.sh";
          # General git aliases complementing scmpuff's numbered-file shortcuts
          # (scmpuff already defines gs, ga, gd, gl, gco, grs).
          g = "git";
          gaa = "git add .";
          gap = "git add -p";
          gb = "git branch";
          gba = "git branch -a";
          gbd = "git branch -d";
          gbD = "git branch -D";
          gc = "git commit -v";
          gca = "git commit -v -a";
          gcam = "git commit -a -m";
          gcm = "git commit -m";
          gcb = "git checkout -b";
          gdc = "git diff --cached";
          gf = "git fetch";
          gfa = "git fetch --all --prune";
          gm = "git merge";
          gpl = "git pull";
          gps = "git push";
          gpsf = "git push --force-with-lease";
          grb = "git rebase";
          grba = "git rebase --abort";
          grbc = "git rebase --continue";
          grbi = "git rebase -i";
          gst = "git stash";
          gstl = "git stash list";
          gstp = "git stash pop";
          gsw = "git switch";
          gswc = "git switch -c";
          usb-ssh = "~/the.files/usb-ssh.sh";
          zyi = "mosh yifuwuqi -- zellij attach -c main";
          pps = "podman ps";
          ppsa = "podman ps -a";
          pimg = "podman images";
          pex = "podman exec -it";
          plog = "podman logs";
          pstop = "podman stop";
          prm = "podman rm";
          prmi = "podman rmi";
          prun = "podman run";
          pbuild = "podman build";
          ppull = "podman pull";
          ppush = "podman push";
          ptop = "podman top";
          pstats = "podman stats";
          pinspect = "podman inspect";
          pc = "podman-compose";
          pcu = "podman-compose up";
          pcud = "podman-compose up -d";
          pcd = "podman-compose down";
          pcl = "podman-compose logs";
          pclf = "podman-compose logs -f";
          pcps = "podman-compose ps";
          pcr = "podman-compose restart";
          pprune = "podman system prune";
          pinfo = "podman info";
          pversion = "podman version";
        }
        (lib.mkIf config.programs.yazi.enable { yy = "y"; })
      ];

      # Autoloaded from $fpath; bodies here, no function wrappers needed.
      siteFunctions = {
        jira = ''
          local company="$1"
          local ticket="$2"
          local url="https://''${company}.atlassian.net/browse/''${ticket}"
          echo "$url"
        '';
        gh-pr = ''
          gh pr create -a @me --fill-verbose -B "$1"
        '';
      };

      initContent = builtins.readFile ../assets/dotfiles/zshrc;
    };
  };
}
