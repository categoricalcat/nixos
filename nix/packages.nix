{
  flake = {
    # Path, not flake-parts' flakeModules module: that module aliases
    # `flakeModule` to `flakeModules.default`, which `nix flake check` evaluates.
    flakeModules.treefmt = ./treefmt.nix;
    nixosModules.arr = ../modules/arr/module.nix;
  };

  perSystem =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      packages = {
        arr = pkgs.callPackage ../packages/arr { };
        digarr = pkgs.callPackage ../packages/digarr { };
        digarr-reconcile = pkgs.callPackage ../packages/digarr/reconcile.nix { };
        jellyfin = pkgs.callPackage ../packages/jellyfin { };
        torrent-indexer = pkgs.callPackage ../packages/arr/torrent-indexer.nix { };
        ci-bridge = pkgs.callPackage ../packages/ci-bridge { };
        typst = pkgs.callPackage ../packages/typst { };
        zero-parades = pkgs.callPackage ../packages/zero-parades { };
        fluxer = pkgs.callPackage ../packages/fluxer { };
        firecrawl-mcp = pkgs.callPackage ../packages/firecrawl-mcp { };
        sillytavern = pkgs.callPackage ../packages/sillytavern { };
        ts-lib = pkgs.callPackage ../packages/ts-lib { };
        eslint-env = pkgs.callPackage ../packages/ts-lib/eslint { };
        secrets = pkgs.callPackage ../secrets { };
        mk-passwd = pkgs.callPackage ../secrets/mk-passwd.nix { };
        update-hashes = pkgs.callPackage ../packages/update-hashes { };
      };

      # `nix flake check` builds checks and only evaluates packages.
      # `docs-generated` is already built by `docs-registry-sync`. `doCheck`
      # runs as part of the build.
      checks = lib.mapAttrs' (name: drv: lib.nameValuePair "package-${name}" drv) (
        removeAttrs config.packages [
          "docs-generated"
        ]
      );
    };
}
