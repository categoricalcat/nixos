{
  lib,
  pkgs,
  ...
}:

let
  sources = pkgs.callPackage ../../nix/sources.nix { };
  mkPort =
    default: description:
    lib.mkOption {
      type = lib.types.port;
      inherit default description;
    };
in
{
  imports = [
    ./services.nix
    ./reconcile.nix
    ./seerr.nix
    ./vpn.nix
    ./slskd.nix
    ./bitmagnet.nix
  ];

  options.yi.services.arr = {
    enable = lib.mkEnableOption "declarative Arr media, VPN download, Seerr, and Soulseek stack";

    metricsDir = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Node exporter directory for aggregate Arr metrics.";
    };
    package = lib.mkOption {
      type = lib.types.package;
      description = "Arr tooling package providing arr-reconcile, seerr-settings-overlay, media-audit, and media-rm.";
    };

    cliPackage = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      description = "Wrapped media-audit and media-rm CLIs bound to this host's declarative Arr targets.";
    };

    mediaDir = lib.mkOption {
      type = lib.types.path;
      default = "/persist/media";
      description = "Root directory for media libraries and downloads.";
    };

    localIndexersOnly = lib.mkOption {
      type = lib.types.bool;
      default = false;
      internal = true;
      description = "Limit indexer reconciliation to locally hosted indexers for offline tests.";
    };
    mediaGid = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 330;
      description = "Shared media group ID.";
    };

    containerVolumesDir = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/container-volumes";
      description = "Host directory for container state volumes.";
    };

    systemdHardening = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Baseline systemd serviceConfig hardening attributes applied to Arr units.";
    };

    services = {
      radarr.port = mkPort 7878 "Radarr listen port.";
      sonarr.port = mkPort 8989 "Sonarr listen port.";
      lidarr.port = mkPort 8686 "Lidarr listen port.";
      readarr = {
        enable = lib.mkEnableOption "Readarr integration" // {
          default = true;
        };
        port = mkPort 8787 "Readarr listen port.";
      };
      bazarr = {
        port = mkPort 6767 "Bazarr listen port.";
        domain = lib.mkOption {
          type = lib.types.str;
          default = "bazarr.local";
          description = "Public Bazarr domain allowed in Bazarr Host header checks.";
        };
      };

      prowlarr = {
        port = mkPort 9696 "Prowlarr listen port.";
        domain = lib.mkOption {
          type = lib.types.str;
          default = "prowlarr.local";
          description = "Public Prowlarr domain normalized back to loopback by arr-reconcile.";
        };
      };

      torrentIndexer = {
        package = lib.mkOption {
          type = lib.types.package;
          description = "Torrent-Indexer server package bundled into the local OCI image.";
        };
        port = mkPort 9000 "Torrent-Indexer listen port.";
        uid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 342;
          description = "Torrent-Indexer system user UID.";
        };
        gid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 342;
          description = "Torrent-Indexer system group GID.";
        };
        valkeyUid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 350;
          description = "Torrent-Indexer Valkey cache sidecar user UID.";
        };
        valkeyGid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 350;
          description = "Torrent-Indexer Valkey cache sidecar group GID.";
        };
      };

      seerr.port = mkPort 5055 "Seerr listen port.";

      jellyfin.metricsCredential = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Runtime file containing a Jellyfin API credential for optional catalog metrics.";
      };
      jellyfin.port = lib.mkOption {
        type = lib.types.nullOr lib.types.port;
        default = null;
        description = "Optional Jellyfin local listen port pinned by Seerr settings overlay.";
      };

      qbittorrent = {
        domain = lib.mkOption {
          type = lib.types.str;
          default = "localhost";
          description = "Allowed WebUI reverse proxy name.";
        };
        restrictDownloads = lib.mkEnableOption "mount only the complete and incomplete download directories after checking legacy paths";
        reserveBytes = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 0;
          description = "Pause active downloads below this many available bytes. Zero disables control.";
        };
        port = mkPort 8080 "qBittorrent WebUI host-published port.";
        uid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 331;
          description = "qBittorrent system user UID.";
        };
        imageStream = lib.mkOption {
          type = lib.types.package;
          readOnly = true;
          internal = true;
          description = "Nix-built qBittorrent image stream used by Podman and the resume test.";
        };
      };

      flaresolverr = {
        port = mkPort 8191 "FlareSolverr host-published port.";
        internalPort = mkPort 8191 "FlareSolverr in-namespace listen port.";
        uid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 333;
          description = "FlareSolverr system user UID.";
        };
        gid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 333;
          description = "FlareSolverr system group GID.";
        };
      };

      gluetun = {
        port = mkPort 8889 "Gluetun HTTP proxy host-published port.";
        internalPort = mkPort 8888 "Gluetun HTTP proxy internal port.";
        image = lib.mkOption {
          type = lib.types.str;
          default = sources.oci.gluetun;
          description = "Gluetun OCI container image.";
        };
        network = {
          name = lib.mkOption {
            type = lib.types.str;
            default = "gluetun";
            description = "Podman bridge network name for Gluetun.";
          };
          interface = lib.mkOption {
            type = lib.types.str;
            default = "gluetun0";
            description = "Host bridge interface name for Gluetun.";
          };
          ipv4 = {
            cidr = lib.mkOption {
              type = lib.types.str;
              default = "172.19.0.0/24";
              description = "IPv4 CIDR for the Gluetun bridge network.";
            };
            gateway = lib.mkOption {
              type = lib.types.str;
              default = "172.19.0.1";
              description = "IPv4 gateway address for the Gluetun bridge network.";
            };
            host = lib.mkOption {
              type = lib.types.str;
              default = "172.19.0.2";
              description = "Static container IPv4 address assigned to Gluetun.";
            };
          };
        };
        rotateCalendar = lib.mkOption {
          type = lib.types.str;
          default = "*-*-* 00/6:00:00";
          description = "Systemd OnCalendar schedule for rotating Gluetun VPN.";
        };
        rotateTimerConfig = lib.mkOption {
          type = lib.types.attrsOf lib.types.anything;
          default = { };
          description = "Extra systemd timerConfig attributes for restart-gluetun.timer.";
        };
      };

      slskd = {
        port = mkPort 5030 "slskd WebUI host-published port.";
        listenPort = mkPort 2234 "slskd Soulseek P2P listen port.";
        uid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 341;
          description = "slskd system user UID.";
        };
        image = lib.mkOption {
          type = lib.types.str;
          default = sources.oci.slskd;
          description = "slskd OCI container image.";
        };
      };

      soularr = {
        uid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 340;
          description = "Soularr system user UID.";
        };
        intervalSec = lib.mkOption {
          type = lib.types.ints.positive;
          default = 300;
          description = "Soularr polling interval in seconds.";
        };
      };

      bitmagnet = {
        port = mkPort 3333 "BitMagnet Torznab host-published loopback port.";
        internalPort = mkPort 3333 "BitMagnet HTTP server in-namespace listen port.";
        uid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 348;
          description = "BitMagnet system user UID.";
        };
        gid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 348;
          description = "BitMagnet system group GID shared with bitmagnet-db socket.";
        };
        dbUid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 349;
          description = "BitMagnet isolated PostgreSQL sidecar user UID.";
        };
        dbImage = lib.mkOption {
          type = lib.types.str;
          default = sources.oci.pinepods-postgres;
          description = "Pinned PostgreSQL OCI container image for bitmagnet-db.";
        };
        maxDbBytes = lib.mkOption {
          type = lib.types.ints.positive;
          default = 3 * 1024 * 1024 * 1024;
          description = "PostgreSQL maintenance target in bytes checked after each daily prune.";
        };
        pruneCalendar = lib.mkOption {
          type = lib.types.str;
          default = "*-*-* 04:30:00";
          description = "Systemd OnCalendar schedule for bitmagnet-prune.timer.";
        };
        pruneTimerConfig = lib.mkOption {
          type = lib.types.attrsOf lib.types.anything;
          default = { };
          description = "Extra systemd timerConfig attributes for bitmagnet-prune.timer.";
        };
      };
    };
  };
}
