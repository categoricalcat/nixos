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
        homeVersion = "26.11";
      };

      # Temporary 27.05 transition overrides: nixpkgs unstable rolled to 27.05
      # ahead of home-manager, nixvim, and stylix (26.11). Overlays only
      # transform `pkgs` and cannot suppress module-level release checks
      # (HM/nixvim read `lib.trivial.release` from `inputs.nixpkgs.lib`; stylix
      # compares `config.system.nixos.release`). Remove this block once upstream tags 27.05.
      releaseCheckOverrides = {
        hm.home.enableNixpkgsReleaseCheck = false;
        nixvim.programs.nixvim.version.enableNixpkgsReleaseCheck = false;
        stylix.stylix.enableReleaseChecks = false;
      };
      hmModules = [
        home-manager.nixosModules.home-manager
        {
          home-manager.sharedModules = [
            releaseCheckOverrides.hm
            releaseCheckOverrides.nixvim
          ];
        }
      ];
      stylixModules = [
        stylix.nixosModules.stylix
        releaseCheckOverrides.stylix
      ];
    in
    # https://flake.parts/module-arguments.html
    flake-parts.lib.mkFlake { inherit inputs; } (
      { self, withSystem, ... }:
      {
        _module.args.hmReleaseCheckOverride = releaseCheckOverrides.hm;

        imports = [
          inputs.treefmt-nix.flakeModule
          inputs.git-hooks.flakeModule
          ./nix/treefmt.nix
          ./nix/git-hooks.nix
          ./nix/devshell.nix
          ./nix/deploy.nix
          ./nix/ci.nix
          ./nix/checks.nix
        ];

        flake = {
          # Path, not flake-parts' flakeModules module: that module aliases
          # `flakeModule` to `flakeModules.default`, which `nix flake check` evaluates.
          flakeModules.treefmt = ./nix/treefmt.nix;
          nixosModules.arr = ./packages/arr/module.nix;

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
              releaseCheckOverrides.hm
              releaseCheckOverrides.nixvim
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
              yixiaoqing = mkNixosHost "yixiaoqing" (hmModules ++ stylixModules);
              yitaishi = mkNixosHost "yitaishi" (
                hmModules
                ++ stylixModules
                ++ [
                  inputs.chaotic.nixosModules.default
                  inputs.musnix.nixosModules.musnix
                  inputs.lanzaboote.nixosModules.lanzaboote
                ]
              );
              yifuwuqi = mkNixosHost "yifuwuqi" (
                hmModules
                ++ stylixModules
                ++ [
                  inputs.chaotic.nixosModules.default
                  inputs.hermes-agent.nixosModules.default
                  self.nixosModules.arr
                  {
                    yi.services.arr.package = withSystem "x86_64-linux" ({ config, ... }: config.packages.arr);
                  }
                ]
              );
              yirukou = mkNixosHost "yirukou" [ ];
              yichuang = mkNixosHost "yichuang" (
                hmModules
                ++ [
                  nixos-wsl.nixosModules.default
                ]
              );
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
              typst = pkgs.callPackage ./packages/typst { };
              zero-parades = pkgs.callPackage ./packages/zero-parades { };
              fluxer = pkgs.callPackage ./packages/fluxer { };
              firecrawl-mcp = pkgs.callPackage ./packages/firecrawl-mcp { };
              eslint-env = pkgs.callPackage ./nix/eslint { };
              secrets = pkgs.callPackage ./secrets { };
              default = config.packages.zero-parades;
            };

            checks = {
              yijia = pkgs.runCommand "check-yijia-eval" { } ''
                echo "${builtins.unsafeDiscardStringContext self.homeConfigurations.yijia.activationPackage.drvPath}" > "$out"
              '';
              gateway-failover = pkgs.testers.runNixOSTest ./packages/gateway-failover/test.nix;
              dr-recovery = pkgs.testers.runNixOSTest (import ./secrets/test.nix { sopsNix = sops-nix; });
              arr-vm = pkgs.testers.runNixOSTest (
                import ./packages/arr/test.nix {
                  sopsNix = sops-nix;
                  arrPackage = config.packages.arr;
                }
              );
              # `nix flake check` builds checks and only evaluates packages.
              # `default` aliases zero-parades and `docs-generated` is already
              # built by `docs-registry-sync`. `doCheck` runs as part of the build.
            }
            // lib.mapAttrs' (name: drv: lib.nameValuePair "package-${name}" drv) (
              removeAttrs config.packages [
                "default"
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

    niri-float-sticky = {
      url = "github:probeldev/niri-float-sticky";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    hermes-agent = {
      url = "github:NousResearch/hermes-agent";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        flake-parts.follows = "flake-parts";
        home-manager.follows = "home-manager";
      };
    };
  };
}
