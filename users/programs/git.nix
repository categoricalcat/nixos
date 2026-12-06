{
  config,
  lib,
  pkgs,
  ...
}:
let
  keys = import ../../secrets/keys.nix;
  colors = import ../../modules/theme.nix;

  # Root reads and builds flakes in yi-owned worktrees; the devshell sentinel
  # has no yi signing key. Neither signs as yi — and neither needs a signers
  # file regenerated (root's home is read-only).
  unsignedUsers = [
    "root"
    "devshell"
  ];

  # The signers principal must equal user.email, which lives in the shared
  # asset below — parse it once so the two cannot drift.
  gitEmail =
    let
      emailLine = lib.findFirst (l: builtins.match ".*email = .*" l != null) null (
        lib.splitString "\n" (builtins.readFile ../assets/dotfiles/gitconfig)
      );
    in
    assert emailLine != null;
    builtins.head (
      builtins.match "[[:space:]]*email[[:space:]]*=[[:space:]]*([^[:space:]]+)" emailLine
    );

  # Blend two 6-digit hex colors (ratio in 0..100 towards fg) for theme-derived delta backgrounds.
  blend =
    bgHex: fgHex: ratio:
    let
      mix =
        offset:
        let
          bg = lib.fromHexString (builtins.substring offset 2 bgHex);
          fg = lib.fromHexString (builtins.substring offset 2 fgHex);
        in
        lib.toLower (
          lib.fixedWidthString 2 "0" (lib.toHexString ((bg * (100 - ratio) + fg * ratio) / 100))
        );
    in
    "${mix 0}${mix 2}${mix 4}";

  minusBg = blend colors.base00 colors.base08 28;
  minusBgEmph = blend colors.base00 colors.base08 42;
  plusBg = blend colors.base00 colors.base0B 28;
  plusBgEmph = blend colors.base00 colors.base0B 42;
in
{
  home = {
    packages = [ pkgs.delta ];

    # Include the base dotfiles .gitconfig and override the signing key
    # for NixOS (uses a dedicated git signing key).
    file.".gitconfig" = {
      text = ''
        [include]
        	path = ${../assets/dotfiles/gitconfig}

        [user]
        	signingkey = ${keys.paths.gitSigningKey config.home.homeDirectory}

        [gpg "ssh"]
        	allowedSignersFile = ${config.xdg.configHome}/git/allowed_signers

        [core]
        	pager = env LESS='-R -F -X -S --mouse' ${pkgs.delta}/bin/delta

        [interactive]
        	diffFilter = ${pkgs.delta}/bin/delta --color-only

        [delta]
        	navigate = true
        	side-by-side = true
        	line-numbers = true
        	hyperlinks = true
        	syntax-theme = base16
        	dark = true
        	true-color = always
        	minus-style = "syntax #${minusBg}"
        	minus-emph-style = "syntax #${minusBgEmph}"
        	plus-style = "syntax #${plusBg}"
        	plus-emph-style = "syntax #${plusBgEmph}"
        	
        	line-numbers-minus-style = "#${colors.base08}"
        	line-numbers-plus-style = "#${colors.base0B}"
        	line-numbers-zero-style = "#${colors.base03}"
        	
        	hunk-header-style = "#${colors.base0D}" bold
        	hunk-header-decoration-style = "#${colors.base03}" box

        [merge]
        	conflictstyle = zdiff3

        [diff]
        	colorMoved = default
        ${lib.optionalString (lib.elem config.home.username unsignedUsers) ''
          [commit]
          	gpgsign = false

          [safe]
          	directory = *
        ''}
      '';
      force = true;
    };

    # ssh-signed commits verify against the live git signing key, which is
    # minted per host and lives outside the store — so the signers file is
    # regenerated from it at every activation instead of being declared as
    # content.
    activation.gitAllowedSigners = lib.hm.dag.entryAfter [ "writeBoundary" ] (
      lib.optionalString (!lib.elem config.home.username unsignedUsers) ''
        mkdir -p "${config.xdg.configHome}/git"
        pub="${keys.paths.gitSigningKey config.home.homeDirectory}"
        if [ -r "$pub" ]; then
          printf '%s %s\n' "${gitEmail}" "$(cat "$pub")" \
            > "${config.xdg.configHome}/git/allowed_signers"
        fi
      ''
    );
  };

  # GitHub CLI with extensions (gh-dash, gh-stack).
  programs.gh = {
    enable = true;
    extensions = [
      pkgs.gh-dash
      pkgs.gh-stack
    ];
    settings = {
      git_protocol = "ssh";
      prompt = "enabled";
      pager = "${pkgs.delta}/bin/delta";
    };
  };
}
