# Declarative Servarr API reconciler: keeps Prowlarr's applications, proxy,
# Torrent-Indexer BR, and downstream *arr download clients, indexers, and root
# folders pinned to local listeners and current sops API keys.
{
  config,
  lib,
  pkgs,
  allAddresses,
  systemdHardening,
  ...
}:

let
  addrs = allAddresses.hosts.${config.networking.hostName};
  inherit (addrs) services;
  lanHost = addrs.network.lan.ipv4.host;
  arrApps = [
    "radarr"
    "sonarr"
    "lidarr"
    "readarr"
  ];
  secretNames = [ "prowlarr" ] ++ arrApps;

  arrTargets = (pkgs.formats.json { }).generate "arr-reconcile-targets.json" {
    prowlarrUrl = "http://127.0.0.1:${toString services.prowlarr.port}";
    prowlarrDomain = services.prowlarr.domain;
    flaresolverrUrl = "http://127.0.0.1:${toString services.flaresolverr.port}/";
    torrentIndexer = {
      name = "Torrent-Indexer BR";
      definitionName = "torrent-indexer";
    };
    qbittorrent = {
      host = "127.0.0.1";
      inherit (services.qbittorrent) port;
      useSsl = false;
      urlBase = "";
    };
    apps = {
      radarr = {
        url = "http://127.0.0.1:${toString services.radarr.port}";
        apiVersion = "v3";
        rootFolder = "/persist/media/movies";
      };
      sonarr = {
        url = "http://127.0.0.1:${toString services.sonarr.port}";
        apiVersion = "v3";
        rootFolder = "/persist/media/tv";
      };
      readarr = {
        url = "http://127.0.0.1:${toString services.readarr.port}";
        apiVersion = "v1";
        rootFolder = "/persist/media/books";
      };
      lidarr = {
        url = "http://${lanHost}:${toString services.lidarr.port}";
        apiVersion = "v1";
        rootFolder = "/persist/media/music";
        categoryField = "musicCategory";
        category = "music";
      };
    };
  };

  arrReconcile = pkgs.writeShellApplication {
    name = "arr-reconcile";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 ${./arr-reconcile.py} "$@"
    '';
  };
in
{
  options.yi.services.arr.reconcile = lib.mkOption {
    type = lib.types.attrsOf lib.types.package;
    internal = true;
    readOnly = true;
    default = {
      package = arrReconcile;
      targets = arrTargets;
    };
    description = "Evaluated Servarr API reconciler package and target payload shared with flake checks.";
  };

  config = {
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
        arrReconcile
      ];
      serviceConfig = systemdHardening // {
        Type = "oneshot";
        # switch-to-configuration only restarts active units; keep active so
        # restartTriggers and sops restartUnits re-run reconciliation.
        RemainAfterExit = true;
        DynamicUser = true;
        ExecStart = "${lib.getExe arrReconcile} ${arrTargets} %d";
        IPAddressDeny = "any";
        IPAddressAllow = [
          "localhost"
          lanHost
        ];
        LoadCredential = map (
          name: "${name}:${config.sops.secrets."arr/${name}_api_key".path}"
        ) secretNames;
      };
    };
  };
}
