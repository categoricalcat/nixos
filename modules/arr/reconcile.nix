# Declarative Servarr API reconciler: keeps Prowlarr's applications, proxy,
# Torrent-Indexer BR, and downstream *arr download clients, indexers, and root
# folders pinned to local listeners and current sops API keys.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.yi.services.arr;
  inherit (cfg) mediaDir;
  inherit (cfg.services)
    prowlarr
    flaresolverr
    qbittorrent
    radarr
    sonarr
    readarr
    lidarr
    ;
  secretNames = [
    "prowlarr"
    "radarr"
    "sonarr"
    "lidarr"
    "readarr"
  ];

  arrTargets = (pkgs.formats.json { }).generate "arr-reconcile-targets.json" {
    prowlarrUrl = "http://127.0.0.1:${toString prowlarr.port}";
    prowlarrDomain = prowlarr.domain;
    flaresolverrUrl = "http://127.0.0.1:${toString flaresolverr.port}/";
    torrentIndexer = {
      name = "Torrent-Indexer BR";
      definitionName = "torrent-indexer";
    };
    qbittorrent = {
      host = "127.0.0.1";
      inherit (qbittorrent) port;
      useSsl = false;
      urlBase = "";
    };
    apps = {
      radarr = {
        url = "http://127.0.0.1:${toString radarr.port}";
        apiVersion = "v3";
        rootFolder = "${mediaDir}/movies";
      };
      sonarr = {
        url = "http://127.0.0.1:${toString sonarr.port}";
        apiVersion = "v3";
        rootFolder = "${mediaDir}/tv";
      };
      readarr = {
        url = "http://127.0.0.1:${toString readarr.port}";
        apiVersion = "v1";
        rootFolder = "${mediaDir}/books";
      };
      lidarr = {
        url = "http://127.0.0.1:${toString lidarr.port}";
        apiVersion = "v1";
        rootFolder = "${mediaDir}/music";
        categoryField = "musicCategory";
        category = "music";
      };
    };
  };
in
{
  config = lib.mkIf cfg.enable {
    sops.secrets = lib.genAttrs (map (name: "arr/${name}_api_key") secretNames) (_: {
      restartUnits = [ "arr-reconcile.service" ];
    });

    systemd.services.arr-reconcile = {
      description = "Reconcile Prowlarr and *arr loopback wiring, clients, indexers, and root folders";
      after = map (name: "${name}.service") secretNames;
      wants = map (name: "${name}.service") secretNames;
      wantedBy = [ "multi-user.target" ];
      restartTriggers = [
        arrTargets
        cfg.package
      ];
      # Node.js JIT needs writable executable mappings, and its fs layer
      # chowns (@chown sits outside @system-service; same exception as
      # packages/arr/seerr.nix and the servarr units).
      serviceConfig =
        removeAttrs cfg.systemdHardening [
          "MemoryDenyWriteExecute"
          "ProcSubset"
        ]
        // {
          SystemCallFilter = lib.splitString " " "@system-service ~@privileged @chown";
          Type = "oneshot";
          # switch-to-configuration only restarts active units; keep active so
          # restartTriggers and sops restartUnits re-run reconciliation.
          RemainAfterExit = true;
          DynamicUser = true;
          ExecStart = "${lib.getExe' cfg.package "arr-reconcile"} ${arrTargets} %d";
          IPAddressDeny = "any";
          IPAddressAllow = "localhost";
          LoadCredential = map (
            name: "${name}:${config.sops.secrets."arr/${name}_api_key".path}"
          ) secretNames;
        };
    };
  };
}
