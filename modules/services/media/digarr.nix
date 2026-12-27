# Declarative Digarr music discovery companion for Lidarr, Jellyfin, slskd,
# and local llama-cpp. Runs natively on loopback backed by host PostgreSQL 18
# (peer auth over /run/postgresql) and trusts Authelia's forwarded identity
# over yifuwuqi's mTLS local ingress.
{
  addresses,
  config,
  lib,
  ...
}:

let
  cfg = config.yi.services.digarr;
  ai = import ../ai/models.nix { inherit lib; };
  digarr = addresses.services.digarr;
  postgres = addresses.services.postgresql;
  database = postgres.databases.digarr;
  backupSlot = config.yi.maintenance.slots.backups;

  useLidarr = (config.services.lidarr.enable or false) && cfg.lidarrApiKeySecret != null;
  useLlamaCpp = (config.services.llama-cpp-node.enable or false) && cfg.aiModel != null;
  hasLocalIngress = config.services.nginx.enable && (config.yi.ingress.role or null) == "local";
in
{
  options.yi.services.digarr = {
    enable = lib.mkEnableOption "Digarr music discovery companion";

    package = lib.mkOption {
      type = lib.types.package;
      description = "Digarr package providing the built server and web UI.";
    };

    systemdHardening = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Baseline systemd serviceConfig hardening attributes applied to digarr.service.";
    };

    encryptionKeySecret = lib.mkOption {
      type = lib.types.str;
      default = "services/digarr/encryption_key";
      description = "SOPS secret name holding the 32-byte hex AES-256-GCM DIGARR_ENCRYPTION_KEY.";
    };

    lidarrApiKeySecret = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "arr/lidarr_api_key";
      description = "Optional SOPS secret name for Lidarr API key wiring when Lidarr is enabled.";
    };

    aiModel = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = ai.defaultModels.opencodeResearch.name;
      description = "Local llama-cpp model ID wired as default AI_MODEL when llama-cpp-node is enabled.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = addresses.services ? digarr;
        message = "modules/services/media/digarr.nix: host registry lacks services.digarr.";
      }
      {
        assertion = config.services.postgresql.enable && (postgres.databases or { }) ? digarr;
        message = "modules/services/media/digarr.nix: requires services.postgresql.enable and postgresql.databases.digarr.";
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
      ${cfg.lidarrApiKeySecret} = { };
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
      services.digarr = {
        description = "Digarr music discovery companion";
        wantedBy = [ "multi-user.target" ];
        requires = [ "postgresql.service" ];
        wants = [
          "network-online.target"
          "sops-install-secrets.service"
        ]
        ++ lib.optional useLidarr "lidarr.service"
        ++ lib.optional useLlamaCpp "llama-cpp.service";
        after = [
          "network-online.target"
          "postgresql.service"
          "sops-install-secrets.service"
        ]
        ++ lib.optional useLidarr "lidarr.service"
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
          LIDARR_URL = "http://127.0.0.1:${toString addresses.services.lidarr.port}";
        }
        // lib.optionalAttrs useLlamaCpp {
          AI_PROVIDER = "openai-compatible";
          AI_BASE_URL = "http://127.0.0.1:${toString addresses.services.llama-cpp.port}/v1";
          AI_MODEL = cfg.aiModel;
        };

        # Bun JIT needs writable executable mappings, reads non-pid /proc, and
        # its fs layer uses @chown (same exception set as nodeMinus).
        serviceConfig =
          removeAttrs cfg.systemdHardening [
            "MemoryDenyWriteExecute"
            "ProcSubset"
          ]
          // {
            SystemCallFilter = lib.splitString " " "@system-service ~@privileged @chown";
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

      timers."postgresqlBackup-${database}" = {
        inherit (backupSlot) timerConfig;
      };
    };
  };
}
