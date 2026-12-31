# https://flake.parts/module-arguments.html
{
  self,
  inputs,
  withSystem,
  ...
}:
let
  global = {
    version = "27.05";
    homeVersion = "27.05";
  };
  theme = import ../modules/theme.nix;

  # Temporary 27.05 transition override: nixpkgs unstable, home-manager, and
  # nixvim are on 27.05, while stylix is still on 26.11 (`stylix/release.nix`
  # compares `config.system.nixos.release` and `config.home.version.release`).
  # Remove once upstream stylix bumps to 27.05.
  stylixModules = [
    inputs.stylix.nixosModules.stylix
    { stylix.enableReleaseChecks = false; }
  ];

  # Every host shares specialArgs and SOPS; entries below carry only the
  # meaningful per-host differences (including Home Manager where used).
  mkNixosHost =
    name: extraModules:
    inputs.nixpkgs.lib.nixosSystem {
      specialArgs = { inherit inputs global theme; };
      modules = [
        { networking.hostName = name; }
        inputs.sops-nix.nixosModules.sops
        ../hosts/${name}/configuration.nix
      ]
      ++ extraModules;
    };
in
{
  flake = {
    nixosConfigurations = {
      yixiaoqing = mkNixosHost "yixiaoqing" (
        [ inputs.home-manager.nixosModules.home-manager ] ++ stylixModules
      );
      yitaishi = mkNixosHost "yitaishi" (
        [
          inputs.home-manager.nixosModules.home-manager
          inputs.chaotic.nixosModules.default
          inputs.musnix.nixosModules.musnix
          inputs.lanzaboote.nixosModules.lanzaboote
        ]
        ++ stylixModules
      );
      yifuwuqi = mkNixosHost "yifuwuqi" (
        [
          inputs.home-manager.nixosModules.home-manager
          inputs.chaotic.nixosModules.default
          self.nixosModules.arr
          {
            yi.services = {
              arr = {
                package = withSystem "x86_64-linux" ({ config, ... }: config.packages.arr);
                services.torrentIndexer.package = withSystem "x86_64-linux" (
                  { config, ... }: config.packages.torrent-indexer
                );
              };
              nixCache.package = withSystem "x86_64-linux" ({ config, ... }: config.packages.ci-bridge);
              digarr = {
                package = withSystem "x86_64-linux" ({ config, ... }: config.packages.digarr);
                reconcilePackage = withSystem "x86_64-linux" ({ config, ... }: config.packages.digarr-reconcile);
              };
              jellyfin.package = withSystem "x86_64-linux" ({ config, ... }: config.packages.jellyfin);
              sillytavern.tools = withSystem "x86_64-linux" ({ config, ... }: config.packages.sillytavern);
            };
          }
        ]
        ++ stylixModules
      );
      yirukou = mkNixosHost "yirukou" [ inputs.impermanence.nixosModules.impermanence ];
      yichuang = mkNixosHost "yichuang" [
        inputs.home-manager.nixosModules.home-manager
        inputs.nixos-wsl.nixosModules.default
      ];
    };

    homeConfigurations.yijia = inputs.home-manager.lib.homeManagerConfiguration {
      pkgs = import inputs.nixpkgs {
        system = "x86_64-linux";
        config.allowUnfree = true;
        overlays = (import ./overlays.nix) ++ [ inputs.antigravity.overlays.default ];
      };
      extraSpecialArgs = {
        inherit inputs global theme;
      };
      modules = [
        ../users/home/yijia.nix
        { home.stateVersion = global.homeVersion; }
      ];
    };
  };

  perSystem =
    { pkgs, ... }:
    {
      # `nix flake check` skips homeConfigurations; this forces yijia to evaluate.
      checks.yijia = pkgs.runCommand "check-yijia-eval" { } ''
        echo "${builtins.unsafeDiscardStringContext self.homeConfigurations.yijia.activationPackage.drvPath}" > "$out"
      '';
    };
}
