{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.yi.services.arr;
  inherit (cfg) lanHost mediaDir mediaGid;
  inherit (cfg.services)
    radarr
    sonarr
    lidarr
    readarr
    bazarr
    prowlarr
    torrentIndexer
    flaresolverr
    ;
  envFile = config.sops.templates."arr-secrets.env".path;

  # Recyclarr's `custom_formats` accepts only TRaSH guide trash_ids, so a local
  # release-title regex ships as a `custom-formats` resource provider. ptBrId is
  # the contract between that JSON and the instance config; the score lives once
  # as `trash_scores.default`, which recyclarr reads as DefaultScore.
  ptBrId = "ptbr-dubbed-dual-audio";
  # Paths here are relative to RECYCLARR_CONFIG_DIR (/var/lib/recyclarr).
  ptBrDir = "custom-formats";

  ptBrFormat = (pkgs.formats.json { }).generate "${ptBrId}.json" {
    trash_id = ptBrId;
    trash_scores.default = 50;
    name = "pt-BR Dubbed / Dual Audio";
    specifications = [
      {
        name = "pt-BR";
        implementation = "ReleaseTitleSpecification";
        negate = false;
        required = false;
        # Matches "Dual-Áudio", "DUALÁUDIO" and "_DUBLADO_" while rejecting "dualpixel".
        fields.value = "(?i)(?:^|[^a-z0-9])(dublado|dual[\\W_]?(?:[aá]udio)|pt[\\W_]?br)(?:$|[^a-z0-9])";
      }
    ];
  };

  recyclarrSettings = (pkgs.formats.yaml { }).generate "recyclarr-settings.yml" {
    resource_providers =
      map
        (service: {
          name = "ptbr-${service}";
          type = "custom-formats";
          inherit service;
          path = ptBrDir;
        })
        [
          "radarr"
          "sonarr"
        ];
  };

  ptBrCustomFormats = [
    {
      trash_ids = [ ptBrId ];
      assign_scores_to = [ { name = "All-in-One"; } ];
    }
  ];

  # felipemarinho97/torrent-indexer exposes a JSON API rather than Torznab, so
  # Prowlarr consumes it through a custom Cardigann definition.
  torrentIndexerDef = pkgs.replaceVars ./torrent-indexer.yml {
    port = toString torrentIndexer.port;
  };

  # radarr and sonarr get this set from nixpkgs; its lidarr, readarr and prowlarr modules set none of it
  servarrHardening =
    removeAttrs cfg.systemdHardening [
      "ProtectSystem"
      "MemoryDenyWriteExecute"
    ]
    // {
      RemoveIPC = true;
      SystemCallFilter = lib.splitString " " "@system-service ~@privileged ~@debug ~@mount @chown";
    };

  # Upstream radarr/sonarr/bazarr modules default UMask/PrivateUsers; override to share mediaDir.
  mediaService = {
    UMask = lib.mkForce "0002";
    PrivateUsers = lib.mkForce "identity";
    ReadWritePaths = [ mediaDir ];
  };

  # The Authelia gate on yirukou is the only login in front of the UIs; API
  # clients keep using the arr/*_api_key secrets.
  externalAuth.method = "External";
in
lib.mkIf cfg.enable {
  sops.secrets = {
    "arr/radarr_api_key".restartUnits = [
      "radarr.service"
      "bazarr.service"
    ];
    "arr/sonarr_api_key".restartUnits = [
      "sonarr.service"
      "bazarr.service"
    ];
    "arr/lidarr_api_key".restartUnits = [ "lidarr.service" ];
    "arr/readarr_api_key".restartUnits = [ "readarr.service" ];
    "arr/prowlarr_api_key".restartUnits = [ "prowlarr.service" ];
  };

  sops.templates."arr-secrets.env".content = ''
    RADARR__AUTH__APIKEY=${config.sops.placeholder."arr/radarr_api_key"}
    SONARR__AUTH__APIKEY=${config.sops.placeholder."arr/sonarr_api_key"}
    LIDARR__AUTH__APIKEY=${config.sops.placeholder."arr/lidarr_api_key"}
    READARR__AUTH__APIKEY=${config.sops.placeholder."arr/readarr_api_key"}
    PROWLARR__AUTH__APIKEY=${config.sops.placeholder."arr/prowlarr_api_key"}
  '';

  users = {
    groups = {
      media.gid = mediaGid;
      torrent-indexer.gid = torrentIndexer.gid;
    };
    users.torrent-indexer = {
      isSystemUser = true;
      inherit (torrentIndexer) uid;
      group = "torrent-indexer";
    };
  };

  systemd.tmpfiles.rules = [
    "d ${mediaDir} 2775 root media - -"
    "d ${mediaDir}/downloads 2775 root media - -"
    "d ${mediaDir}/downloads/incomplete 2775 root media - -"
    "d ${mediaDir}/downloads/complete 2775 root media - -"
    "d ${mediaDir}/movies 2775 root media - -"
    "d ${mediaDir}/tv 2775 root media - -"
    "d ${mediaDir}/music 2775 root media - -"
    "d ${mediaDir}/books 2775 root media - -"
  ];

  services = {
    radarr = {
      enable = true;
      group = "media";
      settings.server = {
        inherit (radarr) port;
        bindaddress = "127.0.0.1";
      };
      settings.auth = externalAuth;
    };
    sonarr = {
      enable = true;
      group = "media";
      settings.server = {
        inherit (sonarr) port;
        bindaddress = "127.0.0.1";
      };
      settings.auth = externalAuth;
    };
    # soularr reaches Lidarr over the LAN address, so it keeps a non-loopback
    # bind; the local ingress fronts it there too (upstreamLan).
    lidarr = {
      enable = true;
      group = "media";
      settings.server = {
        inherit (lidarr) port;
        bindaddress = lanHost;
      };
      settings.auth = externalAuth;
    };
    readarr = {
      enable = true;
      group = "media";
      settings.server = {
        inherit (readarr) port;
        bindaddress = "127.0.0.1";
      };
      settings.auth = externalAuth;
    };
    bazarr = {
      enable = true;
      group = "media";
      settings = {
        general = {
          inherit (bazarr) port;
          ip = "127.0.0.1";
          use_sonarr = true;
          use_radarr = true;
        };
        # No login of its own; the Authelia gate fronts the UI.
        auth.type = null;
        sonarr = {
          ip = "127.0.0.1";
          inherit (sonarr) port;
          base_url = "";
          ssl = false;
          apikey._secret = config.sops.secrets."arr/sonarr_api_key".path;
        };
        radarr = {
          ip = "127.0.0.1";
          inherit (radarr) port;
          base_url = "";
          ssl = false;
          apikey._secret = config.sops.secrets."arr/radarr_api_key".path;
        };
      };
    };
    prowlarr = {
      enable = true;
      settings.server = {
        inherit (prowlarr) port;
        bindaddress = "127.0.0.1";
      };
      settings.auth = externalAuth;
    };

    recyclarr = {
      enable = true;
      configuration = {
        radarr = {
          radarr-main = {
            base_url = "http://127.0.0.1:${toString radarr.port}";
            api_key = {
              _secret = config.sops.secrets."arr/radarr_api_key".path;
            };
            quality_definition = {
              type = "movie";
            };
            quality_profiles = [ { name = "All-in-One"; } ];
            custom_formats = ptBrCustomFormats;
          };
        };
        sonarr = {
          sonarr-main = {
            base_url = "http://127.0.0.1:${toString sonarr.port}";
            api_key = {
              _secret = config.sops.secrets."arr/sonarr_api_key".path;
            };
            quality_definition = {
              type = "series";
            };
            quality_profiles = [ { name = "All-in-One"; } ];
            custom_formats = ptBrCustomFormats;
          };
        };
      };
    };
  };

  virtualisation.oci-containers.containers.torrent-indexer = {
    # Trivy 2026-11: 39 C+H (all fixable); :latest == newest release 0.15.3 —
    # the upstream image pre-dates the fixes. Accepted; auto-update tracks fixes.
    inherit (torrentIndexer) image;
    # Share gluetun's network namespace (like FlareSolverr): outbound traffic
    # goes through the VPN and FlareSolverr is reachable on 127.0.0.1.
    dependsOn = [ "gluetun" ];
    extraOptions = [ "--network=container:${cfg.services.gluetun.network.name}" ];
    user = "${toString config.users.users.torrent-indexer.uid}:${toString config.users.groups.torrent-indexer.gid}";
    environment = {
      # 8080 is taken by qBittorrent inside the shared namespace; the host
      # publishes this port through gluetun.
      PORT = toString torrentIndexer.port;
      # Same netns as FlareSolverr: use the in-container listen port, not the host publish.
      FLARESOLVERR_URL = "http://127.0.0.1:${toString flaresolverr.internalPort}";
    };
  };

  systemd.services = {
    radarr.serviceConfig = mediaService // {
      EnvironmentFile = envFile;
    };
    sonarr.serviceConfig = mediaService // {
      EnvironmentFile = envFile;
    };
    lidarr.serviceConfig =
      servarrHardening
      // mediaService
      // {
        EnvironmentFile = envFile;
      };
    readarr.serviceConfig =
      servarrHardening
      // mediaService
      // {
        EnvironmentFile = envFile;
      };
    bazarr.serviceConfig = mediaService;
    prowlarr = {
      preStart = lib.mkAfter ''
        install -Dm644 ${torrentIndexerDef} /var/lib/prowlarr/Definitions/Custom/torrent-indexer.yml
      '';
      serviceConfig = servarrHardening // {
        PrivateUsers = true;
        EnvironmentFile = envFile;
      };
    };
    recyclarr = {
      # The module generates only config.yml; the pt-BR custom format needs a
      # settings.yml and its JSON alongside it. Recyclarr's keys arrive via
      # LoadCredential, so this unit gets no EnvironmentFile.
      preStart = lib.mkAfter ''
        install -Dm644 ${recyclarrSettings} /var/lib/recyclarr/settings.yml
        install -Dm644 ${ptBrFormat} /var/lib/recyclarr/${ptBrDir}/${ptBrId}.json
      '';
    };
    "podman-torrent-indexer" = {
      after = [ "podman-gluetun.service" ];
      bindsTo = [ "podman-gluetun.service" ];
      partOf = [ "podman-gluetun.service" ];
    };
  };
}
