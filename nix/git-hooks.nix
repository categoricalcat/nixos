_: {
  perSystem =
    {
      pkgs,
      ...
    }:
    {
      pre-commit = {
        check.enable = true;
        settings.hooks = {
          # treefmt already runs deadnix, nixf-diagnose, statix, and nixfmt via
          # config.treefmt.build.wrapper (nix/treefmt.nix).
          treefmt.enable = true;
          gitleaks.enable = true;

          flake-check = {
            enable = false;
            name = "nix flake check";
            entry = "${pkgs.writeShellScript "flake-check" ''
              echo "Running flake check..."
              nix flake check --no-build
            ''}";
            files = "\\.(nix|lock)$";
            pass_filenames = false;
          };
        };
      };
    };
}
