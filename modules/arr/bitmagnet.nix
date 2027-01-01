# Declarative BitMagnet local DHT Torznab indexer:
# - Minimal Nix-built OCI image wrapping pkgs.bitmagnet inside Gluetun's VPN
#   network namespace so 100% of DHT traffic rides ProtonVPN's kill-switch.
# - Publishes ONLY Torznab on loopback (no unauthenticated WebUI,
#   GraphQL, import, or pprof endpoints; no Nginx vhost).
# - Backed by an air-gapped (--network=none) PostgreSQL 18 sidecar over a
#   private Unix socket (/run/bitmagnet-pg) so host Postgres and backups stay
#   untouched and VPN rotations never interrupt Postgres.
# - Daily bitmagnet-prune.timer checks database size to keep NVMe usage bounded.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.yi.services.arr;
  inherit (cfg) containerVolumesDir;
  inherit (cfg.services) bitmagnet gluetun;
  inherit (import ../virtualisation/container-identity.nix { inherit lib; }) pin;
  podmanBin = lib.getExe' config.virtualisation.podman.package "podman";
  # Distinct from /run/bitmagnet-db, which NixOS oci-containers claims as
  # root-owned RuntimeDirectory=bitmagnet-db for the container's cidfile.
  socketDir = "/run/bitmagnet-pg";
  containerSocketDir = "/var/run/postgresql";
  dbName = "bitmagnet";
  dbUser = "postgres";
  # Air-gapped Unix-socket-only sidecar (--network=none, unreachable off-box;
  # same posture as pinepods-db and firecrawl-postgres).
  dbPassword = "bitmagnet";
  torznabCapsUrl = "http://127.0.0.1:${toString bitmagnet.port}/torznab/api?t=caps";

  bitmagnetImage = pkgs.dockerTools.streamLayeredImage {
    name = "localhost/bitmagnet-nix";
    contents = [
      pkgs.dockerTools.caCertificates
      pkgs.dockerTools.fakeNss
      pkgs.dumb-init
      pkgs.bitmagnet
    ];
    extraCommands = ''
      mkdir -p tmp ${lib.removePrefix "/" containerSocketDir}
      chmod 1777 tmp
    '';
    config = {
      User = "${toString (pin bitmagnet.uid)}:${toString (pin bitmagnet.gid)}";
      Entrypoint = [
        (lib.getExe' pkgs.dumb-init "dumb-init")
        "--"
      ];
      Cmd = [
        (lib.getExe pkgs.bitmagnet)
        "worker"
        "run"
        "--keys=http_server"
        "--keys=queue_server"
        "--keys=dht_crawler"
      ];
      Env = [
        "HOME=/tmp"
        "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
      ];
      WorkingDir = "/tmp";
    };
  };
  bitmagnetRef = "${bitmagnetImage.imageName}:${bitmagnetImage.imageTag}";

  ensureDbScript = pkgs.writeShellApplication {
    name = "bitmagnet-ensure-db";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.postgresql_18
    ];
    text = ''
      export PGHOST="''${BITMAGNET_PG_SOCKET:-${socketDir}}"
      export PGUSER=${lib.escapeShellArg dbUser}
      export PGPASSWORD=${lib.escapeShellArg dbPassword}

      ready=0
      for _ in $(seq 1 30); do
        if pg_isready -t 2 -h "$PGHOST" -U "$PGUSER" -d postgres >/dev/null 2>&1; then
          ready=1
          break
        fi
        sleep 1
      done
      if [ "$ready" -ne 1 ]; then
        echo "bitmagnet-ensure-db: PostgreSQL socket $PGHOST not ready after 30s" >&2
        exit 1
      fi

      db_exists=$(psql -v ON_ERROR_STOP=1 -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '${dbName}'")
      if [ "$db_exists" != "1" ]; then
        psql -v ON_ERROR_STOP=1 -d postgres -c "CREATE DATABASE ${dbName}"
      fi
    '';
  };

  postStartScript = pkgs.writeShellApplication {
    name = "bitmagnet-post-start";
    runtimeInputs = [
      config.virtualisation.podman.package
      pkgs.coreutils
      pkgs.curl
    ];
    text = ''
      for _ in $(seq 1 60); do
        if curl -fsS --connect-timeout 2 --max-time 5 ${lib.escapeShellArg torznabCapsUrl} >/dev/null 2>&1; then
          exit 0
        fi
        if [ "$(podman container inspect -f '{{.State.Running}}' bitmagnet 2>/dev/null || echo false)" != "true" ]; then
          echo "podman-bitmagnet: container stopped before Torznab became ready" >&2
          exit 1
        fi
        sleep 1
      done
      echo "podman-bitmagnet: Torznab endpoint on ${torznabCapsUrl} did not become ready" >&2
      exit 1
    '';
  };

  pruneScript = pkgs.writeShellApplication {
    name = "bitmagnet-prune";
    runtimeInputs = [
      pkgs.postgresql_18
      pkgs.coreutils
    ];
    text = ''
      socket_dir="''${BITMAGNET_PG_SOCKET:-${socketDir}}"
      pgdata_dir="''${BITMAGNET_PGDATA:-${containerVolumesDir}/bitmagnet/pgdata}"
      max_db_bytes="''${BITMAGNET_MAX_DB_BYTES:-${toString bitmagnet.maxDbBytes}}"
      export PGHOST="$socket_dir"
      export PGUSER=${lib.escapeShellArg dbUser}
      export PGDATABASE=${lib.escapeShellArg dbName}
      export PGPASSWORD=${lib.escapeShellArg dbPassword}

      export PGCONNECT_TIMEOUT=5 PGOPTIONS="-c lock_timeout=5000 -c statement_timeout=300000"
      for _ in {1..15}; do
        if pg_isready -q -t 1; then break; fi
        sleep 1
      done
      pg_isready -q -t 1 || { echo "Database unavailable" >&2; exit 1; }
      measure() { psql -v ON_ERROR_STOP=1 -tAc "SELECT pg_database_size('${dbName}')"; }
      check_space() {
        local available
        available=$(stat -f -c '%a %S' "$pgdata_dir")
        if (( ''${available% *} * ''${available#* } < $1 + 1073741824 )); then
          echo "Insufficient free space for safe compaction" >&2
          exit 1
        fi
      }
      check_space "$(measure)"

      psql -v ON_ERROR_STOP=1 <<'SQL'
        DO $$
        BEGIN
          IF to_regclass('public.queue_jobs') IS NOT NULL THEN
            DELETE FROM queue_jobs
            WHERE status IN ('processed', 'failed')
              AND created_at < now() - interval '1 day';
          END IF;

          IF to_regclass('public.torrents') IS NOT NULL
             AND to_regclass('public.torrent_contents') IS NOT NULL THEN
            DELETE FROM torrents t
            WHERE t.created_at < now() - interval '14 days'
              AND NOT EXISTS (
                SELECT 1
                FROM torrent_contents tc
                WHERE tc.info_hash = t.info_hash
                  AND tc.content_type IS NOT NULL
              );
          END IF;
        END $$;

        VACUUM (ANALYZE);
      SQL

      # pg_database_size() never shrinks inside a DELETE transaction, so measure
      # outside the transaction and run VACUUM FULL between bounded 25% passes
      # to reclaim pages back to ext4 without ever emptying the torrents table.
      for _ in 1 2 3; do
        db_size=$(measure)
        if [ "$db_size" -le "$max_db_bytes" ]; then
          break
        fi

        check_space "$db_size"
        has_torrents=$(psql -v ON_ERROR_STOP=1 -tAc "SELECT to_regclass('public.torrents') IS NOT NULL")
        if [ "$has_torrents" != "t" ]; then
          break
        fi

        total=$(psql -v ON_ERROR_STOP=1 -tAc "SELECT count(*) FROM torrents")
        if [ "$total" -le 1 ]; then
          echo "bitmagnet-prune: db size $db_size exceeds cap $max_db_bytes with $total torrent(s); compacting once and stopping"
          psql -v ON_ERROR_STOP=1 -c "VACUUM (FULL, ANALYZE);"
          break
        fi

        echo "bitmagnet-prune: db size $db_size exceeds cap $max_db_bytes; evicting oldest 25% of $total torrents and compacting"
        deleted=$(psql -v ON_ERROR_STOP=1 -tAc "
          WITH doomed AS (
            SELECT info_hash
            FROM torrents
            ORDER BY created_at ASC
            LIMIT (SELECT LEAST(count(*) - 1, GREATEST(1, count(*) / 4)) FROM torrents)
          ),
          removed AS (
            DELETE FROM torrents
            WHERE info_hash IN (SELECT info_hash FROM doomed)
            RETURNING 1
          )
          SELECT count(*) FROM removed;
        ")
        if [ "$deleted" -le 0 ]; then
          break
        fi

        psql -v ON_ERROR_STOP=1 -c "VACUUM (FULL, ANALYZE);"
      done
      final=$(measure)
      echo "bitmagnet-prune: database bytes $final"
      if [ -n "''${STATE_DIRECTORY:-}" ]; then
        echo "arr_bitmagnet_database_bytes $final" > "$STATE_DIRECTORY/size.new"
        mv "$STATE_DIRECTORY/size.new" "$STATE_DIRECTORY/size"
      fi
      if [ "$final" -gt "$max_db_bytes" ]; then
        echo "Maintenance target still exceeded" >&2
        exit 1
      fi
    '';
  };
in
lib.mkIf cfg.enable {
  users = {
    groups.bitmagnet.gid = pin bitmagnet.gid;
    users = {
      bitmagnet = {
        isSystemUser = true;
        uid = pin bitmagnet.uid;
        group = "bitmagnet";
      };
      bitmagnet-db = {
        isSystemUser = true;
        uid = pin bitmagnet.dbUid;
        group = "bitmagnet";
      };
    };
  };

  systemd.tmpfiles.rules = [
    "d ${socketDir} 0770 bitmagnet-db bitmagnet - -"
    "d ${containerVolumesDir}/bitmagnet 0755 root root - -"
    "d ${containerVolumesDir}/bitmagnet/pgdata 0700 bitmagnet-db bitmagnet - -"
  ];

  virtualisation.oci-containers.containers = {
    bitmagnet-db = {
      image = bitmagnet.dbImage;
      user = "${toString config.users.users.bitmagnet-db.uid}:${toString config.users.groups.bitmagnet.gid}";
      extraOptions = [
        "--network=none"
        "--shm-size=256m"
        "--memory=1g"
      ];
      cmd = [
        "postgres"
        "-c"
        "listen_addresses="
        "-c"
        "shared_buffers=256MB"
      ];
      environment = {
        POSTGRES_DB = dbName;
        POSTGRES_USER = dbUser;
        POSTGRES_PASSWORD = dbPassword;
        PGDATA = "/var/lib/pgdata/pgdata";
      };
      volumes = [
        "${containerVolumesDir}/bitmagnet/pgdata:/var/lib/pgdata"
        "${socketDir}:${containerSocketDir}"
      ];
    };

    bitmagnet = {
      image = bitmagnetRef;
      dependsOn = [
        "gluetun"
        "bitmagnet-db"
      ];
      extraOptions = [
        "--network=container:${gluetun.network.name}"
        "--memory=1g"
      ];
      user = "${toString config.users.users.bitmagnet.uid}:${toString config.users.groups.bitmagnet.gid}";
      environment = {
        POSTGRES_HOST = containerSocketDir;
        POSTGRES_NAME = dbName;
        POSTGRES_USER = dbUser;
        POSTGRES_PASSWORD = dbPassword;
        POSTGRES_SSL_MODE = "disable";
        HTTP_SERVER_LOCAL_ADDRESS = "0.0.0.0:${toString bitmagnet.internalPort}";
        # Expose only Torznab; disable unauthenticated webui/graphql/import/pprof.
        HTTP_SERVER_OPTIONS = "torznab";
        TMDB_ENABLED = "false";
        CLASSIFIER_DELETE_XXX = "true";
        DHT_CRAWLER_SCALING_FACTOR = "2";
        DHT_CRAWLER_SAVE_FILES_THRESHOLD = "50";
        DHT_CRAWLER_SAVE_PIECES = "false";
        PROCESSOR_CONCURRENCY = "1";
        LOG_LEVEL = "info";
      };
      volumes = [
        "${socketDir}:${containerSocketDir}"
      ];
    };
  };

  systemd = {
    services = {
      "podman-bitmagnet-db" = {
        preStart = ''
          ${lib.getExe' pkgs.coreutils "install"} -d -m 0770 -o bitmagnet-db -g bitmagnet ${lib.escapeShellArg socketDir}
        '';
      };

      "podman-bitmagnet" = {
        bindsTo = [ "podman-gluetun.service" ];
        partOf = [ "podman-gluetun.service" ];
        preStart = ''
          ${podmanBin} image exists ${bitmagnetRef} || ${bitmagnetImage} | ${podmanBin} load
          ${lib.getExe ensureDbScript}
        '';
        postStart = lib.getExe postStartScript;
      };

      bitmagnet-prune = {
        description = "Prune BitMagnet DHT database to check disk usage against target";
        after = [ "podman-bitmagnet-db.service" ];
        wants = [ "podman-bitmagnet-db.service" ];
        serviceConfig = cfg.systemdHardening // {
          Type = "oneshot";
          User = "bitmagnet";
          Group = "bitmagnet";
          IPAddressDeny = "any";
          ReadWritePaths = [ socketDir ];
          StateDirectory = "bitmagnet-prune";
          TimeoutStartSec = "25min";
          ExecStart = lib.getExe pruneScript;
        };
      };
    };

    timers.bitmagnet-prune = {
      description = "Daily BitMagnet DHT database size-cap prune";
      wantedBy = [ "timers.target" ];
      timerConfig = bitmagnet.pruneTimerConfig // {
        OnCalendar = bitmagnet.pruneCalendar;
        Persistent = true;
      };
    };
  };
}
