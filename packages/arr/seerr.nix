# Seerr machine-client wiring: pins Radarr, Sonarr and configured Jellyfin
# endpoints in settings.json to their local listeners and injects sops API keys
# so Seerr never hits the Authelia gate on *.aset.love.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.yi.services.arr;
  inherit (cfg.services)
    radarr
    sonarr
    jellyfin
    seerr
    ;
  servarrServer = port: {
    hostname = "127.0.0.1";
    inherit port;
    useSsl = false;
    baseUrl = "";
  };
  seerrTargets = (pkgs.formats.json { }).generate "seerr-loopback-targets.json" (
    {
      radarr = servarrServer radarr.port;
      sonarr = servarrServer sonarr.port;
    }
    // lib.optionalAttrs (jellyfin.port != null) {
      jellyfin = {
        ip = "127.0.0.1";
        inherit (jellyfin) port;
        useSsl = false;
        urlBase = "";
      };
    }
  );
in
{
  config = lib.mkIf cfg.enable {
    services.seerr = {
      enable = true;
      inherit (seerr) port;
    };

    sops.secrets = {
      "arr/radarr_api_key".restartUnits = [ "seerr.service" ];
      "arr/sonarr_api_key".restartUnits = [ "seerr.service" ];
    };

    systemd.services.seerr = {
      preStart = ''
        ${lib.getExe' cfg.package "seerr-settings-overlay"} \
          ${lib.escapeShellArg "${lib.removeSuffix "/" config.services.seerr.configDir}/settings.json"} \
          ${seerrTargets} \
          "$CREDENTIALS_DIRECTORY"
      '';
      # Node.js JIT needs writable executable mappings, and its fs layer chowns
      # (@chown sits outside @system-service; same exception as servarrHardening).
      serviceConfig =
        removeAttrs cfg.systemdHardening [
          "MemoryDenyWriteExecute"
          "ProcSubset"
        ]
        // {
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
