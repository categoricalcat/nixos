{
  pkgs,
  allAddresses,
  config,
  lib,
  ...
}:

let
  addrs = allAddresses.hosts.${config.networking.hostName};
  inherit (addrs.services.pinepods) domain port;
  podmanBin = lib.getExe' config.virtualisation.podman.package "podman";
  patchedImage = "localhost/pinepods:patched";
  sources = pkgs.callPackage ../../../nix/sources.nix { };
  inherit (import ../../../modules/virtualisation/container-identity.nix { inherit lib; }) pin;
  containerfile = pkgs.writeText "pinepods.Containerfile" ''
    FROM ${sources.oci.pinepods}
    RUN apk upgrade --no-cache
  '';
in
{
  options.yi.services.pinepods.enable = lib.mkEnableOption "Pinepods container stack";

  config = lib.mkIf config.yi.services.pinepods.enable {
    # pinepods itself keeps the shared media group for the downloads volume.
    users = {
      groups = {
        pinepods-db.gid = pin 338;
        pinepods-valkey.gid = pin 339;
      };
      users = {
        pinepods-db = {
          isSystemUser = true;
          uid = pin 338;
          group = "pinepods-db";
        };
        pinepods-valkey = {
          isSystemUser = true;
          uid = pin 339;
          group = "pinepods-valkey";
        };
        pinepods = {
          isSystemUser = true;
          uid = pin 344;
          group = "media";
        };
      };
    };

    systemd.services = {
      init-pinepods-network = {
        description = "Create Pinepods container network";
        after = [ "network.target" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = [
            "-${podmanBin} network create --ignore pinepods_net"
            "-${podmanBin} network create --ignore --internal pinepods_internal"
          ];
        };
      };
      "podman-pinepods-db" = {
        requires = [ "init-pinepods-network.service" ];
        after = [ "init-pinepods-network.service" ];
      };
      "podman-pinepods-valkey" = {
        requires = [ "init-pinepods-network.service" ];
        after = [ "init-pinepods-network.service" ];
      };
      "podman-pinepods" = {
        requires = [ "init-pinepods-network.service" ];
        after = [ "init-pinepods-network.service" ];
        preStart = ''
          ${podmanBin} image exists ${patchedImage} \
            || ${podmanBin} build --pull=missing -t ${patchedImage} -f ${containerfile} ${pkgs.emptyDirectory}
        '';
      };
      # Keep Alpine packages and base image current during the maintenance window
      # (localhost/ images are skipped by podman auto-update's registry check).
      podman-auto-update.postStart = ''
        old_id=$(${podmanBin} image inspect --format '{{.Id}}' ${patchedImage} 2>/dev/null || true)
        if ${podmanBin} build --pull=newer --no-cache -t ${patchedImage} -f ${containerfile} ${pkgs.emptyDirectory}; then
          new_id=$(${podmanBin} image inspect --format '{{.Id}}' ${patchedImage})
          if [ -n "$old_id" ] && [ "$old_id" != "$new_id" ]; then
            ${lib.getExe' pkgs.systemd "systemctl"} try-restart podman-pinepods.service
          fi
        fi
      '';
    };

    virtualisation.oci-containers.containers = {
      pinepods-db = {
        # alpine variant of the same official major: drops the debian trixie
        # base that carried ~150 C+H (Trivy 2026-11). The existing PGDATA was
        # initdb'd under glibc — one-time dump/restore, not in-place reuse.
        image = sources.oci.pinepods-postgres;
        user = "${toString config.users.users.pinepods-db.uid}:${toString config.users.groups.pinepods-db.gid}";
        extraOptions = [ "--network=pinepods_internal" ];
        environment = {
          POSTGRES_DB = "pinepods_database";
          POSTGRES_USER = "postgres";
          # Internal-only network, unreachable off-box (same posture as firecrawl_internal)
          POSTGRES_PASSWORD = "pinepods";
          PGDATA = "/var/lib/pgdata/pgdata";
        };
        volumes = [ "/var/lib/container-volumes/pinepods/pgdata:/var/lib/pgdata" ];
      };

      pinepods-valkey = {
        image = sources.oci.pinepods-valkey;
        user = "${toString config.users.users.pinepods-valkey.uid}:${toString config.users.groups.pinepods-valkey.gid}";
        # Cache with no host volume; the image's /data stays owned by the
        # in-image valkey user, so persistence is off entirely.
        cmd = [
          "valkey-server"
          "--save"
          ""
        ];
        extraOptions = [ "--network=pinepods_internal" ];
      };

      pinepods = {
        # Patched locally with `apk upgrade` on top of upstream 0.9.2 to pick up
        # Alpine security fixes (ffmpeg 8.1.4-r0, nginx 1.30.7-r0).
        image = patchedImage;
        ports = [ "127.0.0.1:${toString port}:8040" ];
        extraOptions = [
          "--network=pinepods_internal"
          "--network=pinepods_net"
          "--umask=0002"
        ];
        environment = {
          SEARCH_API_URL = "https://search.pinepods.online/api/search";
          PEOPLE_API_URL = "https://people.pinepods.online";
          HOSTNAME = "https://${domain}";
          DB_TYPE = "postgresql";
          DB_HOST = "pinepods-db";
          DB_PORT = "5432";
          DB_USER = "postgres";
          DB_PASSWORD = "pinepods";
          DB_NAME = "pinepods_database";
          VALKEY_HOST = "pinepods-valkey";
          VALKEY_PORT = "6379";
          DEBUG_MODE = "false";
          TZ = config.time.timeZone;
          # The startup script remaps its in-image user to these and execs
          # horust via su-exec, so every process runs as this identity.
          PUID = toString config.users.users.pinepods.uid;
          PGID = toString config.users.groups.media.gid;
        };
        volumes = [
          "/persist/media/podcasts:/opt/pinepods/downloads"
          "/var/lib/container-volumes/pinepods/backups:/opt/pinepods/backups"
        ];
        dependsOn = [
          "pinepods-db"
          "pinepods-valkey"
        ];
      };
    };

    systemd.tmpfiles.rules = [
      "d /var/lib/container-volumes/pinepods 0755 root root - -"
      # initdb as the container account needs the data dir owned by it
      "d /var/lib/container-volumes/pinepods/pgdata 0700 pinepods-db pinepods-db - -"
      "d /var/lib/container-volumes/pinepods/backups 0775 pinepods media - -"
      "d /persist/media/podcasts 2775 root media - -"
    ];
  };
}
