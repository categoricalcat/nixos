# Seerr machine-client wiring: pins Radarr, Sonarr and configured Jellyfin
# endpoints in settings.json to their local listeners and injects sops API keys
# so Seerr never hits the Authelia gate on *.aset.love.
{
  config,
  lib,
  pkgs,
  allAddresses,
  systemdHardening,
  ...
}:

let
  inherit (allAddresses.hosts.${config.networking.hostName}.services)
    radarr
    sonarr
    jellyfin
    jellyseerr
    ;
  servarrServer = port: {
    hostname = "127.0.0.1";
    inherit port;
    useSsl = false;
    baseUrl = "";
  };
  seerrOverlay = pkgs.writeShellApplication {
    name = "seerr-settings-overlay";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = builtins.readFile ./seerr-settings-overlay.sh;
  };
  seerrTargets = (pkgs.formats.json { }).generate "seerr-loopback-targets.json" {
    radarr = servarrServer radarr.port;
    sonarr = servarrServer sonarr.port;
    jellyfin = {
      ip = "127.0.0.1";
      inherit (jellyfin) port;
      useSsl = false;
      urlBase = "";
    };
  };
in
{
  options.yi.services.seerr.settingsOverlay = lib.mkOption {
    type = lib.types.attrsOf lib.types.package;
    internal = true;
    readOnly = true;
    default = {
      package = seerrOverlay;
      targets = seerrTargets;
    };
    description = "Evaluated Seerr settings overlay package and target payload shared with flake checks.";
  };

  config = {
    services.seerr = {
      enable = true;
      inherit (jellyseerr) port;
    };

    sops.secrets = {
      "arr/radarr_api_key".restartUnits = [ "seerr.service" ];
      "arr/sonarr_api_key".restartUnits = [ "seerr.service" ];
    };

    systemd.services.seerr = {
      preStart = ''
        ${lib.getExe seerrOverlay} \
          ${lib.escapeShellArg "${lib.removeSuffix "/" config.services.seerr.configDir}/settings.json"} \
          ${seerrTargets} \
          "$CREDENTIALS_DIRECTORY"
      '';
      # Node.js JIT needs writable executable mappings, and its fs layer chowns
      # (@chown sits outside @system-service; same exception as servarrHardening).
      serviceConfig = removeAttrs systemdHardening [ "MemoryDenyWriteExecute" ] // {
        SystemCallFilter = lib.splitString " " "@system-service ~@privileged @chown";
        UMask = "0077";
        LoadCredential = [
          "radarr:${config.sops.secrets."arr/radarr_api_key".path}"
          "sonarr:${config.sops.secrets."arr/sonarr_api_key".path}"
        ];
      };
    };
  };
}
