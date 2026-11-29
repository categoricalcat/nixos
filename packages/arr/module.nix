{
  config,
  lib,
  pkgs,
  ...
}:

let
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
  ];

  options.yi.services.arr = {
    enable = lib.mkEnableOption "declarative Arr media, VPN download, Seerr, and Soulseek stack";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./default.nix { };
      description = "Arr tooling package providing arr-reconcile and seerr-settings-overlay.";
    };

    lanHost = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Host LAN IPv4 address used by Lidarr and Gluetun outbound routing.";
    };

    mediaDir = lib.mkOption {
      type = lib.types.path;
      default = "/persist/media";
      description = "Root directory for media libraries and downloads.";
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

    timeZone = lib.mkOption {
      type = lib.types.str;
      default = if config.time.timeZone != null then config.time.timeZone else "UTC";
      description = "Time zone passed to container workloads.";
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
      readarr.port = mkPort 8787 "Readarr listen port.";
      bazarr.port = mkPort 6767 "Bazarr listen port.";

      prowlarr = {
        port = mkPort 9696 "Prowlarr listen port.";
        domain = lib.mkOption {
          type = lib.types.str;
          default = "prowlarr.local";
          description = "Public Prowlarr domain normalized back to loopback by arr-reconcile.";
        };
      };

      torrentIndexer = {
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
        image = lib.mkOption {
          type = lib.types.str;
          default = "docker.io/felipemarinho97/torrent-indexer:latest";
          description = "Torrent-Indexer OCI container image.";
        };
      };

      seerr.port = mkPort 5055 "Seerr listen port.";

      jellyfin.port = lib.mkOption {
        type = lib.types.nullOr lib.types.port;
        default = null;
        description = "Optional Jellyfin local listen port pinned by Seerr settings overlay.";
      };

      qbittorrent = {
        port = mkPort 8080 "qBittorrent WebUI host-published port.";
        uid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 331;
          description = "qBittorrent system user UID.";
        };
        image = lib.mkOption {
          type = lib.types.str;
          default = "lscr.io/linuxserver/qbittorrent:latest";
          description = "qBittorrent OCI container image.";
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
          default = "docker.io/qmcgaw/gluetun:latest";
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
          default = "docker.io/slskd/slskd:latest";
          description = "slskd OCI container image.";
        };
      };

      soularr = {
        uid = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 340;
          description = "Soularr system user UID.";
        };
        image = lib.mkOption {
          type = lib.types.str;
          default = "ghcr.io/mrusse/soularr:latest";
          description = "Soularr OCI container image.";
        };
        intervalSec = lib.mkOption {
          type = lib.types.ints.positive;
          default = 300;
          description = "Soularr polling interval in seconds.";
        };
      };
    };
  };
}
