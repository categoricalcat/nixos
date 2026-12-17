# Hydra CI coordinator, local builder, and isolated Harmonia cache on yifuwuqi.
#
# Local PostgreSQL DB ownership stays solely with `hydra-init` (never added to
# `services.postgresql.ensureDatabases` / `pgDatabases`). Builder traffic is
# authenticated with a shared bearer token over Tailscale (`100.69.0.6:24205`),
# UI + live logs sit behind Authelia on yirukou (`hydra.aset.love`), and the
# read-only signed cache serves only CI-approved closures via an isolated
# SQLite store DB (`/var/lib/nix-cache/db.sqlite`).
{
  allAddresses,
  config,
  lib,
  pkgs,
  systemdHardening,
  ...
}:
let
  cfg = config.yi.services.hydra;
  cacheCfg = config.yi.services.nixCache;
  yifuwuqi = allAddresses.hosts.yifuwuqi;
  yitaishi = allAddresses.hosts.yitaishi;
  inherit (yifuwuqi.services) forgejo hydra nix-cache;
  tsIp = yifuwuqi.network.tailscale.ipv4.host;
  backupSlot = config.yi.maintenance.slots.backups;
  hydraLocalUrl = "http://127.0.0.1:${toString hydra.port}";
  forgejoLocalUrl = "http://127.0.0.1:${toString forgejo.httpPort}";
  bridgeBin = lib.getExe cfg.package;
  patchHydraStoreTransfer =
    pkg:
    pkg.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ./store-transfer-deadlock.patch ];
    });

  # Same Node.js relaxation as packages/arr/reconcile.nix.
  nodeHardening =
    removeAttrs systemdHardening [
      "MemoryDenyWriteExecute"
      "ProcSubset"
    ]
    // {
      SystemCallFilter = lib.splitString " " "@system-service ~@privileged @chown";
    };
in
{
  options.yi.services = {
    hydra = {
      enable = lib.mkEnableOption "Hydra CI coordinator and local builder on yifuwuqi";
      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.callPackage ../../../packages/hydra-bridge { };
        description = "Hydra bridge package (jobset reconciler, status reporter, isolated cache DB sync).";
      };
      repoOwner = lib.mkOption {
        type = lib.types.singleLineStr;
        default = "yi";
        description = "Forgejo repository owner for the fleet flake.";
      };
      repoName = lib.mkOption {
        type = lib.types.singleLineStr;
        default = "nixos";
        description = "Forgejo repository name for the fleet flake.";
      };
      keepNr = lib.mkOption {
        type = lib.types.ints.positive;
        default = 3;
        description = "Number of evaluations retained per branch jobset for rollback.";
      };
      checkInterval = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 0;
        description = "Polling interval in seconds (0 = signed Forgejo webhooks + manual triggers only).";
      };
      ciTrigger.enable = lib.mkEnableOption "least-privilege forgejo-trigger Hydra user (eval-jobset role) for Forgejo CI";
      reportStatus.enable = lib.mkEnableOption "posting exact-SHA ci/hydra commit statuses to Forgejo";
    };

    nixCache = {
      enable = lib.mkEnableOption "isolated CI-scoped signed Harmonia binary cache on yifuwuqi";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.enable || cacheCfg.enable) {
      assertions = [
        {
          assertion = config.networking.hostName == "yifuwuqi";
          message = "modules/services/hydra/coordinator.nix: may only be enabled on yifuwuqi";
        }
        {
          assertion = !cacheCfg.enable || cfg.enable;
          message = "yi.services.nixCache.enable requires yi.services.hydra.enable";
        }
      ];
    })

    (lib.mkIf cfg.enable {
      sops = {
        secrets = {
          "tokens/hydra-builder" = {
            owner = "hydra-queue-runner";
            group = "hydra";
            mode = "0440";
            restartUnits = [
              "hydra-queue-runner.service"
              "hydra-builder.service"
            ];
          };
          "tokens/hydra-webhook" = {
            owner = "hydra-www";
            group = "hydra";
            mode = "0400";
            restartUnits = [ "hydra-server.service" ];
          };
          "tokens/hydra-admin-password" = {
            owner = "root";
            group = "root";
            mode = "0400";
            restartUnits = [
              "hydra-bootstrap-admin.service"
              "hydra-sync-jobsets.service"
            ];
          };
        }
        // lib.optionalAttrs cfg.ciTrigger.enable {
          "tokens/hydra-trigger-password" = {
            owner = "nix-builder";
            group = "nogroup";
            mode = "0400";
            restartUnits = [ "hydra-bootstrap-admin.service" ];
          };
        }
        // lib.optionalAttrs cfg.reportStatus.enable {
          "tokens/hydra-forgejo-status" = {
            owner = "root";
            group = "root";
            mode = "0400";
          };
        };
        templates."hydra-webhook.conf" = {
          owner = "hydra-www";
          group = "hydra";
          mode = "0440";
          restartUnits = [
            "hydra-server.service"
            "hydra-notify.service"
            "hydra-send-stats.service"
          ];
          content = ''
            secret = ${config.sops.placeholder."tokens/hydra-webhook"}
          '';
        };
      };

      services = {
        hydra = {
          enable = true;
          hydraURL = "https://${hydra.domain}";
          notificationSender = "hydra@${allAddresses.baseDomain}";
          listenHost = "127.0.0.1";
          inherit (hydra) port;
          useSubstitutes = true;
          minimumDiskFree = 20;
          minimumDiskFreeEvaluator = 10;
          adHoc.enable = false;
          evaluatorSettings = {
            max_concurrent_evals = 1;
            # nix-eval-jobs enforces `workers * max-memory-size` as the shared
            # budget (retried alone up to that cap). The 4096 MiB default OOMs
            # `contracts`, `nixos-yifuwuqi`, and `nixos-yitaishi`; 2 * 4608 MiB
            # (9 GiB) fits all 49 jobs inside the 10G MemoryHigh / 12G MemoryMax cgroup.
            evaluator_workers = 2;
            evaluator_max_memory_size = 4608;
          };
          ws = {
            enable = true;
            bind = {
              address = "127.0.0.1";
              port = hydra.wsPort;
            };
          };
          queueRunner = {
            package = patchHydraStoreTransfer pkgs.hydra-queue-runner;
            grpc = {
              address = tsIp;
              port = hydra.grpcPort;
            };
            rest = {
              address = "127.0.0.1";
              port = hydra.restPort;
            };
            settings.tokenPaths = [ config.sops.secrets."tokens/hydra-builder".path ];
          };
          extraConfig = ''
            ws_endpoint = wss://${hydra.domain}/ws
            <webhooks>
              <gitea>
                Include ${config.sops.templates."hydra-webhook.conf".path}
              </gitea>
            </webhooks>
            <hydra_notify>
              <prometheus>
                listen_address = 127.0.0.1
                port = ${toString hydra.notifyMetricsPort}
              </prometheus>
            </hydra_notify>
          '';
        };

        hydra-builder = {
          enable = true;
          package = patchHydraStoreTransfer pkgs.hydra-builder;
          queueRunnerAddr = "http://${tsIp}:${toString hydra.grpcPort}";
          authorizationFile = config.sops.secrets."tokens/hydra-builder".path;
          settings = {
            inherit (yifuwuqi.nixBuild) systems maxJobs speedFactor;
            supportedFeatures = [
              "nixos-test"
              "benchmark"
              "big-parallel"
              "kvm"
            ];
          };
        };

        postgresqlBackup = {
          enable = true;
          databases = [ "hydra" ];
          startAt = backupSlot.calendar;
        };
      };

      networking.firewall.extraInputRules = ''
        iifname "${yifuwuqi.network.tailscale.interface}" ip saddr ${yitaishi.network.tailscale.ipv4.host} tcp dport ${toString hydra.grpcPort} accept comment "allow yitaishi hydra-builder over tailscale"
      '';

      systemd = {
        slices.system-hydra.sliceConfig = {
          CPUWeight = 50;
          IOWeight = 50;
        };
        sockets.hydra-queue-runner-grpc.socketConfig.FreeBind = true;
        services = {
          hydra-evaluator.serviceConfig = {
            MemoryHigh = "10G";
            MemoryMax = "12G";
          };
          # Upstream nixpkgs omits Requires=hydra-init.service on hydra-ws and
          # file-binds /run/postgresql/.s.PGSQL.5432, leaving a stale socket
          # inode across PostgreSQL restarts.
          hydra-ws.requires = [ "hydra-init.service" ];
          hydra-builder.after = [ "hydra-queue-runner.service" ];

          hydra-bootstrap-admin = {
            description = "Declaratively ensure Hydra admin user matches SOPS credential";
            after = [ "hydra-init.service" ];
            requires = [ "hydra-init.service" ];
            before = [ "hydra-sync-jobsets.service" ];
            wantedBy = [ "multi-user.target" ];
            environment = {
              HYDRA_DATABASE_URL = lib.replaceStrings [ "%" ] [ "%%" ] config.services.hydra.dbUrl;
              HYDRA_CONFIG = "/var/lib/hydra/hydra.conf";
              HYDRA_DATA = "/var/lib/hydra";
            };
            path = [
              pkgs.coreutils
              pkgs.libargon2
              pkgs.openssl
              config.services.hydra.package
            ];
            script = ''
              salt=$(openssl rand -hex 8)
              hash=$(tr -d '\r\n' <"$CREDENTIALS_DIRECTORY/admin-password" \
                | argon2 "$salt" -id -t 3 -k 262144 -p 1 -l 16 -e)
              hydra-create-user admin --role admin --password-hash "$hash"
              ${lib.optionalString cfg.ciTrigger.enable ''
                tsalt=$(openssl rand -hex 8)
                thash=$(tr -d '\r\n' <"$CREDENTIALS_DIRECTORY/trigger-password" \
                  | argon2 "$tsalt" -id -t 3 -k 262144 -p 1 -l 16 -e)
                hydra-create-user forgejo-trigger --wipe-roles --role eval-jobset --password-hash "$thash"
              ''}
            '';
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              User = "hydra";
              Group = "hydra";
              Slice = "system-hydra.slice";
              LoadCredential = [
                "admin-password:${config.sops.secrets."tokens/hydra-admin-password".path}"
              ]
              ++ lib.optional cfg.ciTrigger.enable "trigger-password:${
                config.sops.secrets."tokens/hydra-trigger-password".path
              }";
            };
          };

          hydra-sync-jobsets = {
            description = "Declaratively reconcile Hydra project and branch jobsets";
            after = [
              "hydra-server.service"
              "hydra-bootstrap-admin.service"
            ];
            requires = [
              "hydra-server.service"
              "hydra-bootstrap-admin.service"
            ];
            wantedBy = [ "multi-user.target" ];
            restartTriggers = [
              cfg.package
              (toString cfg.keepNr)
              (toString cfg.checkInterval)
              cfg.repoOwner
              cfg.repoName
            ];
            serviceConfig = nodeHardening // {
              Type = "oneshot";
              RemainAfterExit = true;
              DynamicUser = true;
              IPAddressDeny = "any";
              IPAddressAllow = "localhost";
              LoadCredential = "admin-password:${config.sops.secrets."tokens/hydra-admin-password".path}";
              ExecStart = lib.escapeShellArgs [
                bridgeBin
                "sync-jobsets"
                "--hydra-url"
                hydraLocalUrl
                "--password-file"
                "%d/admin-password"
                "--project"
                "nixos"
                "--repo-url"
                "${forgejoLocalUrl}/${cfg.repoOwner}/${cfg.repoName}"
                "--keep-nr"
                (toString cfg.keepNr)
                "--check-interval"
                (toString cfg.checkInterval)
                "--branches"
                "main,develop"
              ];
            };
          };

          hydra-status-report = lib.mkIf cfg.reportStatus.enable {
            description = "Report exact-SHA Hydra CI commit statuses to Forgejo";
            after = [
              "hydra-server.service"
              "hydra-sync-jobsets.service"
              "forgejo.service"
            ];
            wants = [ "hydra-server.service" ];
            serviceConfig = nodeHardening // {
              Type = "oneshot";
              DynamicUser = true;
              IPAddressDeny = "any";
              IPAddressAllow = "localhost";
              Slice = "system-hydra.slice";
              LoadCredential = "forgejo-token:${config.sops.secrets."tokens/hydra-forgejo-status".path}";
              ExecStart = lib.escapeShellArgs [
                bridgeBin
                "report"
                "--hydra-url"
                hydraLocalUrl
                "--public-hydra-url"
                "https://${hydra.domain}"
                "--forgejo-url"
                forgejoLocalUrl
                "--token-file"
                "%d/forgejo-token"
                "--project"
                "nixos"
                "--jobsets"
                "main,develop"
                "--repo"
                "${cfg.repoOwner}/${cfg.repoName}"
                "--context"
                "ci/hydra"
                "--limit"
                (toString cfg.keepNr)
              ];
            };
          };
        };
        timers = {
          "postgresqlBackup-hydra" = {
            inherit (backupSlot) timerConfig;
          };
          hydra-status-report = lib.mkIf cfg.reportStatus.enable {
            description = "Periodic Hydra -> Forgejo commit status sync";
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnActiveSec = "2m";
              OnUnitActiveSec = "1m";
            };
          };
        };
      };

      environment.systemPackages = [ cfg.package ];
    })

    (lib.mkIf cacheCfg.enable {
      sops.secrets."keys/nix-cache-signing" = {
        owner = "root";
        group = "root";
        mode = "0400";
        restartUnits = [ "harmonia.service" ];
      };

      services.harmonia.cache = {
        enable = true;
        signKeyPaths = [ config.sops.secrets."keys/nix-cache-signing".path ];
        settings = {
          bind = "127.0.0.1:${toString nix-cache.port}";
          priority = 35;
          real_nix_store = "/nix/store";
          nix_db_path = "/var/lib/nix-cache/db.sqlite";
        };
      };

      systemd = {
        tmpfiles.rules = [
          "d /var/lib/nix-cache 0755 hydra hydra -"
          "d /nix/var/nix/gcroots/hydra-cache 0755 hydra hydra -"
        ];
        services = {
          harmonia = {
            after = [ "hydra-cache-init.service" ];
            requires = [ "hydra-cache-init.service" ];
            serviceConfig.ReadOnlyPaths = [ "/var/lib/nix-cache" ];
          };

          hydra-cache-init = {
            description = "Ensure isolated Harmonia SQLite schema exists before harmonia starts";
            before = [ "harmonia.service" ];
            wantedBy = [ "multi-user.target" ];
            serviceConfig = nodeHardening // {
              Type = "oneshot";
              RemainAfterExit = true;
              User = "hydra";
              Group = "hydra";
              UMask = "0022";
              IPAddressDeny = "any";
              ReadWritePaths = [ "/var/lib/nix-cache" ];
              ExecStart = lib.escapeShellArgs [
                bridgeBin
                "init-cache"
                "--cache-db"
                "/var/lib/nix-cache/db.sqlite"
              ];
            };
          };

          hydra-cache-sync = {
            description = "Sync retained Hydra CI closures into isolated Harmonia SQLite DB";
            after = [
              "hydra-server.service"
              "hydra-sync-jobsets.service"
              "hydra-update-gc-roots.service"
            ];
            wants = [ "hydra-server.service" ];
            serviceConfig = nodeHardening // {
              Type = "oneshot";
              User = "hydra";
              Group = "hydra";
              UMask = "0022";
              IPAddressDeny = "any";
              IPAddressAllow = "localhost";
              Slice = "system-hydra.slice";
              ReadOnlyPaths = [ "/nix/var/nix/db" ];
              ReadWritePaths = [
                "/var/lib/nix-cache"
                "/nix/var/nix/gcroots/hydra-cache"
              ];
              ExecStart = lib.escapeShellArgs [
                bridgeBin
                "sync-cache"
                "--hydra-url"
                hydraLocalUrl
                "--project"
                "nixos"
                "--jobsets"
                "main,develop"
                "--keep-nr"
                (toString cfg.keepNr)
                "--host-db"
                "/nix/var/nix/db/db.sqlite"
                "--cache-db"
                "/var/lib/nix-cache/db.sqlite"
                "--gcroots-dir"
                "/nix/var/nix/gcroots/hydra-cache"
              ];
            };
          };
        };
        timers.hydra-cache-sync = {
          description = "Periodic isolated Harmonia cache DB and GC roots sync";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnActiveSec = "2m";
            OnUnitActiveSec = "2m";
          };
        };
      };
    })
  ];
}
