{
  description = "伊的flake~";

  outputs =
    inputs@{
      stylix,
      nixpkgs,
      sops-nix,
      nixos-wsl,
      flake-parts,
      home-manager,
      ...
    }:
    let
      global = {
        version = "27.05";
        homeVersion = "27.05";
      };

      # Temporary 27.05 transition override: nixpkgs unstable, home-manager, and
      # nixvim are on 27.05, while stylix is still on 26.11 (`stylix/release.nix`
      # compares `config.system.nixos.release` and `config.home.version.release`).
      # Remove once upstream stylix bumps to 27.05.
      stylixModules = [
        stylix.nixosModules.stylix
        { stylix.enableReleaseChecks = false; }
      ];
    in
    # https://flake.parts/module-arguments.html
    flake-parts.lib.mkFlake { inherit inputs; } (
      { self, withSystem, ... }:
      {

        imports = [
          inputs.treefmt-nix.flakeModule
          inputs.git-hooks.flakeModule
          ./nix/treefmt.nix
          ./nix/git-hooks.nix
          ./nix/devshell.nix
          ./nix/deploy.nix
          ./nix/ci.nix
          ./nix/checks
        ];

        flake = {
          # Path, not flake-parts' flakeModules module: that module aliases
          # `flakeModule` to `flakeModules.default`, which `nix flake check` evaluates.
          flakeModules.treefmt = ./nix/treefmt.nix;
          nixosModules.arr = ./modules/arr/module.nix;

          homeConfigurations.yijia = home-manager.lib.homeManagerConfiguration {
            pkgs = import nixpkgs {
              system = "x86_64-linux";
              config.allowUnfree = true;
              overlays = import ./nix/overlays.nix;
            };
            extraSpecialArgs = {
              inherit inputs global;
            };
            modules = [
              ./users/home/yijia.nix
              { home.stateVersion = global.homeVersion; }
            ];
          };

          # Every host shares specialArgs and SOPS; entries below carry only the
          # meaningful per-host differences (including Home Manager where used).
          nixosConfigurations =
            let
              mkNixosHost =
                name: extraModules:
                nixpkgs.lib.nixosSystem {
                  specialArgs = { inherit inputs global; };
                  modules = [
                    { networking.hostName = name; }
                    sops-nix.nixosModules.sops
                    ./hosts/${name}/configuration.nix
                  ]
                  ++ extraModules;
                };
            in
            {
              yixiaoqing = mkNixosHost "yixiaoqing" ([ home-manager.nixosModules.home-manager ] ++ stylixModules);
              yitaishi = mkNixosHost "yitaishi" (
                [
                  home-manager.nixosModules.home-manager
                  inputs.chaotic.nixosModules.default
                  inputs.musnix.nixosModules.musnix
                  inputs.lanzaboote.nixosModules.lanzaboote
                ]
                ++ stylixModules
              );
              yifuwuqi = mkNixosHost "yifuwuqi" (
                [
                  home-manager.nixosModules.home-manager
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
                      hydra.package = withSystem "x86_64-linux" ({ config, ... }: config.packages.hydra-bridge);
                      sillytavern.tools = withSystem "x86_64-linux" ({ config, ... }: config.packages.sillytavern);
                    };
                  }
                ]
                ++ stylixModules
              );
              yirukou = mkNixosHost "yirukou" [ inputs.impermanence.nixosModules.impermanence ];
              yichuang = mkNixosHost "yichuang" [
                home-manager.nixosModules.home-manager
                nixos-wsl.nixosModules.default
              ];
            };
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
              arr = pkgs.callPackage ./packages/arr { };
              torrent-indexer = pkgs.callPackage ./packages/arr/torrent-indexer.nix { };
              hydra-bridge = pkgs.callPackage ./packages/hydra-bridge { };
              typst = pkgs.callPackage ./packages/typst { };
              zero-parades = pkgs.callPackage ./packages/zero-parades { };
              fluxer = pkgs.callPackage ./packages/fluxer { };
              firecrawl-mcp = pkgs.callPackage ./packages/firecrawl-mcp { };
              sillytavern = pkgs.callPackage ./packages/sillytavern { };
              eslint-env = pkgs.callPackage ./packages/eslint { };
              secrets = pkgs.callPackage ./secrets { };
              update-hashes = pkgs.callPackage ./packages/update-hashes { };
            };

            checks = {
              yijia = pkgs.runCommand "check-yijia-eval" { } ''
                echo "${builtins.unsafeDiscardStringContext self.homeConfigurations.yijia.activationPackage.drvPath}" > "$out"
              '';
              gateway-failover = pkgs.testers.runNixOSTest ./modules/gateway-failover/test.nix;
              dr-recovery = pkgs.testers.runNixOSTest (import ./secrets/test.nix { sopsNix = sops-nix; });
              arr-vm = pkgs.testers.runNixOSTest (
                import ./modules/arr/test.nix {
                  sopsNix = sops-nix;
                  arrPackage = config.packages.arr;
                  torrentIndexerPackage = config.packages.torrent-indexer;
                }
              );
              # `nix flake check` builds checks and only evaluates packages.
              # `default` aliases zero-parades and `docs-generated` is already
              # built by `docs-registry-sync`. `doCheck` runs as part of the build.
            }
            // lib.mapAttrs' (name: drv: lib.nameValuePair "package-${name}" drv) (
              removeAttrs config.packages [
                "docs-generated"
              ]
            );
          };

        systems = [
          "x86_64-linux"
        ];
      }

    );

  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixos-unstable/nixexprs.tar.zst";

    # Community mesa-git (Mesa main) + binary cache; used by yitaishi's
    # default mesa-git driver set.
    chaotic.url = "github:chaotic-cx/nyx/nyxpkgs-unstable";

    flake-parts.url = "github:hercules-ci/flake-parts";

    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixvim = {
      url = "github:nix-community/nixvim";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    git-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    impermanence = {
      url = "github:nix-community/impermanence";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };

    stylix = {
      url = "github:nix-community/stylix/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    lanzaboote = {
      url = "github:nix-community/lanzaboote/master";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    musnix = {
      url = "github:musnix/musnix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    dms = {
      url = "github:AvengeMedia/DankMaterialShell/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    noctalia = {
      url = "github:noctalia-dev/noctalia";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    noctalia-plugins = {
      url = "github:noctalia-dev/official-plugins";
      flake = false;
    };

    luciole = {
      url = "github:noctalia-dev/luciole";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    umbriel = {
      url = "github:noctalia-dev/umbriel";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    niri = {
      url = "github:sodiboo/niri-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    niri-unstable = {
      url = "github:niri-wm/niri";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    niri-spicy = {
      url = "github:losnoco/niri/spicy-main";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    smithay-spicy = {
      url = "github:losnoco/smithay/spicy-master";
      flake = false;
    };
  };
}
