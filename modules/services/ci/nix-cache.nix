# Standalone isolated Harmonia binary cache on yifuwuqi.
#
# Serves only CI-approved closures indexed into `/var/lib/nix-cache/db.sqlite`
# by `ci-bridge publish` from `main`/`develop` Forgejo Actions runs, never
# arbitrary host `/nix/store` paths. Retains `.drv`s and build outputs via
# `keep-outputs`/`keep-derivations` so CD can push derivers for `vulnix`.
{
  allAddresses,
  config,
  lib,
  systemdHardening,
  ...
}:
let
  cfg = config.yi.services.nixCache;
  inherit (allAddresses.hosts.yifuwuqi.services) nix-cache;

  # Same Node.js relaxation as arr-reconcile.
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
  options.yi.services.nixCache = {
    enable = lib.mkEnableOption "isolated CI-scoped signed Harmonia binary cache on yifuwuqi";
    package = lib.mkOption {
      type = lib.types.package;
      description = "CI bridge package (eval, distributed build fallback, isolated cache DB sync, CD gate).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.networking.hostName == "yifuwuqi";
        message = "modules/services/ci/nix-cache.nix: may only be enabled on yifuwuqi";
      }
    ];

    # Preserve build outputs and `.drv` closures across GC so `ci/deploy.sh`
    # `push_derivers` can copy derivation metadata to remote hosts for `vulnix`.
    nix.settings = {
      keep-outputs = true;
      keep-derivations = true;
    };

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
        "d /var/lib/nix-cache 0755 nix-builder nix-builder -"
        "Z /var/lib/nix-cache - nix-builder nix-builder -"
        "d /nix/var/nix/gcroots/nix-cache 0755 nix-builder nix-builder -"
        "d /nix/var/nix/gcroots/ci-runs 0755 nix-builder nix-builder 1d"
        "d /var/lib/nix-builder/ci-runs 0755 nix-builder nix-builder 1d"
        "d /var/lib/nix-builder/locks 0755 nix-builder nix-builder -"
      ];

      services = {
        harmonia = {
          after = [ "nix-cache-init.service" ];
          requires = [ "nix-cache-init.service" ];
          serviceConfig.ReadOnlyPaths = [ "/var/lib/nix-cache" ];
        };

        nix-cache-init = {
          description = "Ensure isolated Harmonia SQLite schema exists before harmonia starts";
          before = [ "harmonia.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = nodeHardening // {
            Type = "oneshot";
            RemainAfterExit = true;
            User = "nix-builder";
            Group = "nix-builder";
            UMask = "0022";
            IPAddressDeny = "any";
            ReadWritePaths = [ "/var/lib/nix-cache" ];
            ExecStart = lib.escapeShellArgs [
              (lib.getExe cfg.package)
              "init-cache"
              "--cache-db"
              "/var/lib/nix-cache/db.sqlite"
            ];
          };
        };
      };
    };

    environment.systemPackages = [ cfg.package ];
  };
}
