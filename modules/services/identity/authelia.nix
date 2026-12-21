# Authelia: the one login for every gated vhost. yirukou asks its AuthRequest
# endpoint before proxying (mkAuthGate on the nginx proxy vhosts).
#
# Pre-deploy: add this module's sops secrets before the first activation.
# Post-deploy: the first login enrolls the FIDO2 security key (WebAuthn is the
# default 2FA method); TOTP stays available in the portal as the recovery
# method. The one-time enrollment/TOTP confirmations land in
# /var/lib/authelia/notification.txt (read it as root).
{
  config,
  lib,
  allAddresses,
  ...
}:

let
  inherit (allAddresses.hosts.yifuwuqi.services) authelia postgresql;
  database = postgresql.databases.authelia;
  backupSlot = config.yi.maintenance.slots.backups;
  instance = config.services.authelia.instances.main;
in
{
  options.yi.services.authelia.enable = lib.mkEnableOption "Authelia login portal";

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = config.networking.hostName == "yifuwuqi";
          message = "modules/services/identity/authelia.nix: may only be imported on yifuwuqi (its database is yifuwuqi's registry postgres)";
        }
      ];
    }
    (lib.mkIf config.yi.services.authelia.enable {
      assertions = [
        {
          assertion = config.services.redis.servers ? "" && config.services.redis.servers."".enable;
          message = "modules/services/identity/authelia.nix needs host-local valkey for session persistence (enable services.redis.servers.\"\".enable).";
        }
      ];

      sops.secrets = {
        "services/authelia/storage-encryption-key" = { };
        "services/authelia/session-secret" = { };
        "services/authelia/users/yi" = { };
      };

      # Users are declarative and read-only: passwords change in sops, never
      # through Authelia, so reset and change are disabled below.
      sops.templates."authelia-users.yml" = {
        owner = instance.user;
        restartUnits = [ "authelia.service" ];
        content = builtins.toJSON {
          users.yi = {
            displayname = "yi";
            inherit (allAddresses) email;
            password = config.sops.placeholder."services/authelia/users/yi";
          };
        };
      };

      # /run/redis/redis.sock is mode 0660 owned redis:redis.
      users.users.${instance.user}.extraGroups = [ "redis" ];

      services.authelia.instances.main = {
        enable = true;
        # The unsuffixed instance runs as `authelia`, the role the registry
        # database creates, so socket peer auth needs no password.
        name = "";
        secrets = {
          # The JWT secret signs only password-reset links, and reset is off;
          # `manual` lifts the module's demand for one.
          manual = true;
          storageEncryptionKeyFile = config.sops.secrets."services/authelia/storage-encryption-key".path;
          sessionSecretFile = config.sops.secrets."services/authelia/session-secret".path;
        };
        settings = {
          server.address = "tcp://127.0.0.1:${toString authelia.port}/";
          log.level = "info";
          default_2fa_method = "webauthn";
          # Browser prompt shows this name when asking for the security key.
          webauthn.display_name = allAddresses.baseDomain;
          access_control.default_policy = "two_factor";
          authentication_backend = {
            file = {
              path = config.sops.templates."authelia-users.yml".path;
              # Hashes arrive pre-hashed from sops (password_change is disabled
              # below, so Authelia never hashes itself); this pins the gang's
              # canonical Argon2id policy — m=64 MiB, t=3, p=4 — so any future
              # hashing path and the runbook agree. Schema-checked against
              # authelia 4.39.28 via validate-config (plan Stage 6a).
              password = {
                algorithm = "argon2";
                memory = 65536;
                iterations = 3;
                parallelism = 4;
              };
            };
            password_reset.disable = true;
            password_change.disable = true;
          };
          # One cookie for the whole base domain, so a login on any gated host
          # covers every other one.
          session = {
            cookies = [
              {
                domain = allAddresses.baseDomain;
                authelia_url = "https://${authelia.domain}";
              }
            ];
            redis = {
              host = config.services.redis.servers."".unixSocket;
              port = 0;
              database_index = 2;
            };
          };
          storage.postgres = {
            address = "unix://${postgresql.socketDir}/.s.PGSQL.${toString config.services.postgresql.settings.port}";
            inherit database;
            username = database;
          };
          notifier.filesystem.filename = "/var/lib/authelia/notification.txt";
        };
      };

      systemd.services.authelia = {
        requires = [
          "postgresql.target"
          "redis.service"
        ];
        wants = [ "sops-install-secrets.service" ];
        after = [
          "postgresql.target"
          "redis.service"
          "sops-install-secrets.service"
        ];
      };

      # TOTP enrolments are the only state here that config cannot recreate.
      services.postgresqlBackup = {
        enable = true;
        databases = [ database ];
        startAt = backupSlot.calendar;
      };
      systemd.timers."postgresqlBackup-${database}" = {
        inherit (backupSlot) timerConfig;
      };
    })
  ];
}
