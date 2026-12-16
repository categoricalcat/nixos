_: {
  perSystem =
    {
      pkgs,
      ...
    }:
    {
      pre-commit = {
        # CI already runs `checks.treefmt` and `checks.secrets-leak` directly;
        # keep the local git hook installation script without a duplicate check.
        check.enable = false;
        # Use `ln -fs` instead of `nix-store --add-root --indirect` so Nix
        # never leaves `.pre-commit-config.yaml.tmp-*` temp symlinks in the
        # shared repo root (the devshell itself already pins `configFile`).
        settings.addGcRoot = false;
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
