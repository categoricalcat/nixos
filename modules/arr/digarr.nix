# Declarative Digarr music discovery companion for Lidarr, Jellyfin, slskd,
# and local llama-cpp. Runs natively on loopback backed by host PostgreSQL 18
# (peer auth over /run/postgresql) and trusts Authelia's forwarded identity
# over yifuwuqi's mTLS local ingress; digarr-reconcile converges all settings
# and destination targets via Digarr's REST API.
{
  addresses,
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.yi.services.digarr;
  ai = import ../services/ai/models.nix { inherit lib; };
  digarr = addresses.services.digarr;
  postgres = addresses.services.postgresql;
  database = postgres.databases.digarr;
  backupSlot = config.yi.maintenance.slots.backups;

  useLidarr = cfg.reconcile.lidarr && cfg.lidarrApiKeySecret != null;
  useLlamaCpp = (config.services.llama-cpp-node.enable or false) && cfg.aiModel != null;
  useJellyfin = cfg.reconcile.jellyfin && cfg.jellyfinApiKeySecret != null;
  useSlskd = cfg.reconcile.slskd && cfg.slskdApiKeySecret != null;
  reconcileEnabled = cfg.reconcile.enable;
  hasLocalIngress = config.services.nginx.enable && (config.yi.ingress.role or null) == "local";

  jellyfinPort =
    config.yi.services.jellyfin.network.internalHttpPort or addresses.services.jellyfin.port;
  mediaDir = config.yi.services.arr.mediaDir or "/persist/media";
  lidarrUrl = "http://127.0.0.1:${toString addresses.services.lidarr.port}";
  aiBaseUrl = "http://127.0.0.1:${toString addresses.services.llama-cpp.port}/v1";

  reconcileTargets = (pkgs.formats.json { }).generate "digarr-reconcile-targets.json" (
    {
      baseUrl = "http://127.0.0.1:${toString digarr.port}";
      allowedOrigin = "https://${digarr.domain}";
      inherit (cfg) proxyUser;
    }
    // lib.optionalAttrs useLidarr {
      lidarr = {
        url = lidarrUrl;
        publicUrl = "https://${addresses.services.lidarr.domain}";
        apiKeyCredential = "lidarr_api_key";
      };
    }
    // lib.optionalAttrs useLlamaCpp {
      ai = {
        provider = "openai-compatible";
        baseUrl = aiBaseUrl;
        model = cfg.aiModel;
      };
    }
    // lib.optionalAttrs useJellyfin {
      jellyfin = {
        url = "http://127.0.0.1:${toString jellyfinPort}";
        username = cfg.proxyUser;
        libraryName = "Music";
        apiKeyCredential = "jellyfin_api_key";
      };
    }
    // lib.optionalAttrs useSlskd {
      slskd = {
        url = "http://127.0.0.1:${toString addresses.services.slskd.port}";
        apiKeyCredential = "slskd_api_key";
        lidarrDownloadPath = "${mediaDir}/downloads/soulseek";
      };
    }
  );

  reconcileCredentials =
    lib.optional useLidarr "lidarr_api_key:${config.sops.secrets.${cfg.lidarrApiKeySecret}.path}"
    ++ lib.optional useJellyfin "jellyfin_api_key:${
      config.sops.secrets.${cfg.jellyfinApiKeySecret}.path
    }"
    ++ lib.optional useSlskd "slskd_api_key:${config.sops.secrets.${cfg.slskdApiKeySecret}.path}";

  reconcileUnitDeps = [
    "digarr.service"
    "sops-install-secrets.service"
  ]
  ++ lib.optional (config.services.lidarr.enable or false) "lidarr.service"
  ++ lib.optionals (config.services.jellyfin.enable or false) (
    [ "jellyfin.service" ]
    ++ lib.optional (config.yi.services.jellyfin.reconcile.enable or false) "jellyfin-reconcile.service"
  )
  ++ lib.optional (config.yi.services.arr.enable or false) "podman-slskd.service";

  nodeMinusHardening =
    removeAttrs cfg.systemdHardening [
      "MemoryDenyWriteExecute"
      "ProcSubset"
    ]
    // {
      SystemCallFilter = lib.splitString " " "@system-service ~@privileged @chown";
    };
in
{
  options.yi.services.digarr = {
    enable = lib.mkEnableOption "Digarr music discovery companion";

    package = lib.mkOption {
      type = lib.types.package;
      description = "Digarr package providing the built server and web UI.";
    };

    reconcilePackage = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = "Optional digarr-reconcile package converging Digarr integrations over loopback.";
    };

    systemdHardening = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Baseline systemd serviceConfig hardening attributes applied to digarr units.";
    };

    proxyUser = lib.mkOption {
      type = lib.types.str;
      default = "yi";
      description = "Authelia-forwarded admin username reconciled for per-user connections and targets.";
    };

    encryptionKeySecret = lib.mkOption {
      type = lib.types.str;
      default = "services/digarr/encryption_key";
      description = "SOPS secret name holding the 32-byte hex AES-256-GCM DIGARR_ENCRYPTION_KEY.";
    };

    lidarrApiKeySecret = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "arr/lidarr_api_key";
      description = "Optional SOPS secret name for Lidarr API key wiring.";
    };

    jellyfinApiKeySecret = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "services/jellyfin/api_key";
      description = "Optional SOPS secret name for Jellyfin API key wiring.";
    };

    slskdApiKeySecret = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "services/slskd/api_key";
      description = "Optional SOPS secret name for slskd API key wiring.";
    };

    aiModel = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = ai.defaultModels.opencodeResearch.name;
      description = "Local llama-cpp model ID wired as default AI_MODEL when llama-cpp-node is enabled.";
    };

    reconcile = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = cfg.reconcilePackage != null;
        description = "Run digarr-reconcile.service after Digarr starts to converge integrations.";
      };

      lidarr = lib.mkOption {
        type = lib.types.bool;
        default = (config.services.lidarr.enable or false) && cfg.lidarrApiKeySecret != null;
        description = "Reconcile Lidarr server settings and destination target.";
      };

      jellyfin = lib.mkOption {
        type = lib.types.bool;
        default = (config.services.jellyfin.enable or false) && cfg.jellyfinApiKeySecret != null;
        description = "Reconcile Jellyfin listening-history source and playlist destination target.";
      };

      slskd = lib.mkOption {
        type = lib.types.bool;
        default = (config.yi.services.arr.enable or false) && cfg.slskdApiKeySecret != null;
        description = "Reconcile slskd destination target (linked to Lidarr when Lidarr is enabled).";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = addresses.services ? digarr;
        message = "modules/arr/digarr.nix: host registry lacks services.digarr.";
      }
      {
        assertion = config.services.postgresql.enable && (postgres.databases or { }) ? digarr;
        message = "modules/arr/digarr.nix: requires services.postgresql.enable and postgresql.databases.digarr.";
      }
      {
        assertion = !reconcileEnabled || cfg.reconcilePackage != null;
        message = "modules/arr/digarr.nix: reconcile.enable requires reconcilePackage to be set.";
      }
    ];

    users = {
      groups.digarr = { };
      users.digarr = {
        isSystemUser = true;
        group = "digarr";
      };
    };

    sops.secrets = {
      ${cfg.encryptionKeySecret} = { };
    }
    // lib.optionalAttrs useLidarr {
      ${cfg.lidarrApiKeySecret}.restartUnits = lib.optional reconcileEnabled "digarr-reconcile.service";
    }
    // lib.optionalAttrs (reconcileEnabled && useJellyfin) {
      ${cfg.jellyfinApiKeySecret}.restartUnits = [ "digarr-reconcile.service" ];
    }
    // lib.optionalAttrs (reconcileEnabled && useSlskd) {
      ${cfg.slskdApiKeySecret}.restartUnits = [ "digarr-reconcile.service" ];
    };

    sops.templates."digarr.env" = {
      restartUnits = [ "digarr.service" ];
      content = ''
        DIGARR_ENCRYPTION_KEY=${config.sops.placeholder.${cfg.encryptionKeySecret}}
      ''
      + lib.optionalString useLidarr ''
        LIDARR_API_KEY=${config.sops.placeholder.${cfg.lidarrApiKeySecret}}
      '';
    };

    # Authelia on yirukou sets Remote-User across the mTLS-verified hop; map it
    # to the X-Forwarded-User header Digarr's proxy-auth middleware reads.
    services = {
      nginx.virtualHosts = lib.mkIf hasLocalIngress {
        ${digarr.domain}.locations."/".extraConfig = lib.mkAfter ''
          proxy_set_header X-Forwarded-User $http_remote_user;
        '';
      };

      postgresqlBackup = {
        enable = true;
        databases = [ database ];
        startAt = backupSlot.calendar;
      };
    };

    systemd = {
      services = {
        digarr = {
          description = "Digarr music discovery companion";
          wantedBy = [ "multi-user.target" ];
          requires = [ "postgresql.service" ];
          wants = [
            "network-online.target"
            "sops-install-secrets.service"
          ]
          ++ lib.optional (config.services.lidarr.enable or false) "lidarr.service"
          ++ lib.optional useLlamaCpp "llama-cpp.service";
          after = [
            "network-online.target"
            "postgresql.service"
            "sops-install-secrets.service"
          ]
          ++ lib.optional (config.services.lidarr.enable or false) "lidarr.service"
          ++ lib.optional useLlamaCpp "llama-cpp.service";

          environment = {
            NODE_ENV = "production";
            HOST = "127.0.0.1";
            PORT = toString digarr.port;
            DATABASE_URL = "postgresql:///${database}?host=${postgres.socketDir}";
            DIGARR_BACKUP_DIR = "/var/lib/digarr/backups";
            ALLOWED_ORIGIN = "https://${digarr.domain}";
            DIGARR_DISABLE_REGISTRATION = "true";
            DIGARR_MEDIA_SERVER_ALLOW_LOCAL = "true";
            PROXY_AUTH_ENABLED = "true";
            PROXY_AUTH_TRUSTED_PROXIES = "127.0.0.1/32,::1/128";
          }
          // lib.optionalAttrs useLidarr {
            LIDARR_URL = lidarrUrl;
          }
          // lib.optionalAttrs useLlamaCpp {
            AI_PROVIDER = "openai-compatible";
            AI_BASE_URL = aiBaseUrl;
            AI_MODEL = cfg.aiModel;
            # A 20-artist batch takes ~240s at the APU's ~9 tokens/s; leave room
            # for a cold model load and Digarr's 4096-token response cap.
            DIGARR_AI_TIMEOUT_SECONDS = "600";
          };

          # Bun JIT needs writable executable mappings, reads non-pid /proc, and
          # its fs layer uses @chown (same exception set as nodeMinus).
          serviceConfig = nodeMinusHardening // {
            Type = "simple";
            User = "digarr";
            Group = "digarr";
            StateDirectory = "digarr";
            StateDirectoryMode = "0700";
            UMask = "0077";
            WorkingDirectory = "${cfg.package}/share/digarr";
            EnvironmentFile = config.sops.templates."digarr.env".path;
            ExecStart = lib.getExe cfg.package;
            Restart = "on-failure";
            RestartSec = 5;
          };
        };

        digarr-reconcile = lib.mkIf reconcileEnabled {
          description = "Reconcile Digarr Lidarr, Jellyfin, slskd, and local AI integrations";
          after = reconcileUnitDeps;
          wants = reconcileUnitDeps;
          wantedBy = [ "multi-user.target" ];
          restartTriggers = [
            reconcileTargets
            cfg.reconcilePackage
          ];
          serviceConfig = nodeMinusHardening // {
            Type = "oneshot";
            RemainAfterExit = true;
            DynamicUser = true;
            ExecStart = "${lib.getExe cfg.reconcilePackage} ${reconcileTargets} %d";
            IPAddressDeny = "any";
            IPAddressAllow = "localhost";
            LoadCredential = reconcileCredentials;
          };
        };
      };

      timers."postgresqlBackup-${database}" = {
        inherit (backupSlot) timerConfig;
      };
    };
  };
}
