{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.yi.services.arr;
  inherit (cfg) mediaDir mediaGid;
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
  podmanBin = lib.getExe' config.virtualisation.podman.package "podman";
  inherit (import ../virtualisation/container-identity.nix { inherit lib; }) pin;

  # DatabaseTarget wraps NLog in SlowRunningAsyncTargetWrapper (500ms batch
  # timer), leaving only 500ms margin in Thread.Sleep(1000) under builder load.
  # Flushing NLog removes the race without dropping unit tests.
  # Drop once upstream Lidarr and Prowlarr flush NLog in DatabaseTargetFixture.
  flushDatabaseTargetFixture =
    pkg: fixturePath:
    pkg.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace ${lib.escapeShellArg fixturePath} \
          --replace-fail $'using System.Threading;\n' "" \
          --replace-fail 'Thread.Sleep(1000);' 'LogManager.Flush();'
      '';
    });

  torrentIndexerImage = pkgs.dockerTools.streamLayeredImage {
    name = "localhost/torrent-indexer-nix";
    contents = [ pkgs.dockerTools.caCertificates ];
    extraCommands = ''
      mkdir -p tmp
      chmod 1777 tmp
    '';
    config = {
      User = "65534:65534";
      Entrypoint = [
        (lib.getExe' pkgs.dumb-init "dumb-init")
        "--"
      ];
      Cmd = [
        (lib.getExe torrentIndexer.package)
      ];
      Env = [ "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt" ];
      WorkingDir = "/tmp";
    };
  };
  torrentIndexerRef = "${torrentIndexerImage.imageName}:${torrentIndexerImage.imageTag}";

  torrentIndexerValkeyImage = pkgs.dockerTools.streamLayeredImage {
    name = "localhost/torrent-indexer-valkey-nix";
    contents = [
      pkgs.dumb-init
      pkgs.valkey
    ];
    extraCommands = ''
      mkdir -p tmp
      chmod 1777 tmp
    '';
    config = {
      User = "${toString (pin torrentIndexer.valkeyUid)}:${toString (pin torrentIndexer.valkeyGid)}";
      Entrypoint = [
        (lib.getExe' pkgs.dumb-init "dumb-init")
        "--"
      ];
      Cmd = [
        (lib.getExe' pkgs.valkey "valkey-server")
        "--bind"
        "127.0.0.1"
        "--port"
        "6379"
        "--save"
        ""
        "--appendonly"
        "no"
        "--maxmemory"
        "128mb"
        "--maxmemory-policy"
        "allkeys-lru"
        "--dir"
        "/tmp"
      ];
      WorkingDir = "/tmp";
    };
  };
  torrentIndexerValkeyRef = "${torrentIndexerValkeyImage.imageName}:${torrentIndexerValkeyImage.imageTag}";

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
        ]
      ++ [
        {
          name = radarrAnyLanguageDir;
          type = "trash-guides";
          path = radarrAnyLanguageDir;
        }
      ];
  };

  radarrAnimeTrashId = "722b624f9af1e492284c4bc842153a38";
  sonarrAnimeTrashId = "20e0fc959f1f1704bed501f23bdae76f";

  # Recyclarr has no `language` option: it copies the guide's `Original`, which
  # drops Portuguese-only Dublado releases before CF scoring. Local providers
  # load after the official guide and win on equal trash_ids, so preStart
  # refreshes the guide clone and republishes its Radarr profiles with
  # language=Any.
  radarrAnyLanguageDir = "radarr-any-language";
  radarrAnyLanguageMeta = (pkgs.formats.json { }).generate "radarr-any-language-metadata.json" {
    json_paths.radarr.quality_profiles = [ "quality-profiles" ];
  };

  # Shared 720p-2160p WEB + Bluray quality ladder (no Remux, BR-DISK, Raw-HD,
  # or HDTV) used to adopt existing Radarr/Sonarr `All-in-One` profiles onto
  # TRaSH guide-backed profiles without breaking existing library assignments.
  allInOneQualities = [
    { name = "Bluray-2160p"; }
    {
      name = "WEB 2160p";
      qualities = [
        "WEBDL-2160p"
        "WEBRip-2160p"
      ];
    }
    { name = "Bluray-1080p"; }
    {
      name = "WEB 1080p";
      qualities = [
        "WEBDL-1080p"
        "WEBRip-1080p"
      ];
    }
    { name = "Bluray-720p"; }
    {
      name = "WEB 720p";
      qualities = [
        "WEBDL-720p"
        "WEBRip-720p"
      ];
    }
  ];

  mkPtBrCustomFormat = animeTrashId: {
    trash_ids = [ ptBrId ];
    assign_scores_to = [
      { name = "All-in-One"; }
      { trash_id = animeTrashId; }
    ];
  };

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
      "ProcSubset"
    ]
    // {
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
      media.gid = pin mediaGid;
      torrent-indexer.gid = pin torrentIndexer.gid;
      torrent-indexer-valkey.gid = pin torrentIndexer.valkeyGid;
    };
    users = {
      torrent-indexer = {
        isSystemUser = true;
        uid = pin torrentIndexer.uid;
        group = "torrent-indexer";
      };
      torrent-indexer-valkey = {
        isSystemUser = true;
        uid = pin torrentIndexer.valkeyUid;
        group = "torrent-indexer-valkey";
      };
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
    lidarr = {
      enable = true;
      package = flushDatabaseTargetFixture pkgs.lidarr "src/NzbDrone.Core.Test/Instrumentation/DatabaseTargetFixture.cs";
      group = "media";
      settings.server = {
        inherit (lidarr) port;
        bindaddress = "127.0.0.1";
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
          trusted_proxy = [ "127.0.0.1" ];
          allowed_hosts = [
            bazarr.domain
            "127.0.0.1"
            "localhost"
          ];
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
      package = flushDatabaseTargetFixture pkgs.prowlarr "src/NzbDrone.Core.Test/InstrumentationTests/DatabaseTargetFixture.cs";
      settings.server = {
        inherit (prowlarr) port;
        bindaddress = "127.0.0.1";
      };
      settings.auth = externalAuth;
    };

    recyclarr = {
      enable = true;
      configuration = {
        radarr.radarr-main = {
          base_url = "http://127.0.0.1:${toString radarr.port}";
          api_key._secret = config.sops.secrets."arr/radarr_api_key".path;
          delete_old_custom_formats = true;
          quality_definition.type = "movie";
          media_management.propers_and_repacks = "do_not_prefer";
          media_naming = {
            folder = "jellyfin-tmdb";
            movie = {
              rename = true;
              standard = "jellyfin-tmdb";
            };
          };
          quality_profiles = [
            {
              trash_id = "64fb5f9858489bdac2af690e27c8f42f"; # UHD Bluray + WEB
              name = "All-in-One";
              reset_unmatched_scores.enabled = true;
              min_format_score = 0;
              upgrade = {
                allowed = true;
                until_quality = "Bluray-2160p";
                until_score = 10000;
              };
              qualities = allInOneQualities;
            }
            {
              trash_id = radarrAnimeTrashId; # [Anime] Remux-1080p
              reset_unmatched_scores.enabled = true;
            }
          ];
          custom_format_groups.add = [
            {
              # Exclude Bad Dual Groups (-10000 bans Brazilian dual-audio groups
              # such as XiQUEXiQUE, YusukeFLA, GUEIRA, SiGLA, alfaHD).
              trash_id = "a3ac6af01d78e4f21fcb75f601ac96df"; # [Unwanted] Unwanted Formats
              exclude = [ "b6832f586342ef70d9c128d40c07b872" ]; # Bad Dual Groups
            }
            {
              # Prevent Dolby Vision Profile 5 without HDR10 fallback on non-DV Jellyfin clients.
              trash_id = "7fc2751eef7e6bdc70b74136e5e35c76"; # [HDR Formats] DV (w/o HDR fallback)
            }
          ];
          custom_formats = [
            (mkPtBrCustomFormat radarrAnimeTrashId)
            {
              # UHD Bluray + WEB includes UHD Bluray + WEB Tiers; add HD Bluray Tiers for 1080p Bluray.
              trash_ids = [
                "ed27ebfef2f323e964fb1f61391bcb35" # HD Bluray Tier 01
                "c20c8647f2746a1f4c4262b0fbbeeeae" # HD Bluray Tier 02
                "5608c71bcebba0a5e666223bae8c9227" # HD Bluray Tier 03
              ];
              assign_scores_to = [ { name = "All-in-One"; } ];
            }
          ];
        };
        sonarr.sonarr-main = {
          base_url = "http://127.0.0.1:${toString sonarr.port}";
          api_key._secret = config.sops.secrets."arr/sonarr_api_key".path;
          delete_old_custom_formats = true;
          quality_definition.type = "series";
          media_management.propers_and_repacks = "do_not_prefer";
          media_naming = {
            series = "jellyfin-tvdb";
            season = "default";
            episodes = {
              rename = true;
              standard = "default";
              daily = "default";
              anime = "default";
            };
          };
          quality_profiles = [
            {
              trash_id = "c4cadd6b35b95f62c3d47a408e53e2f7"; # WEB-2160p (Combined)
              name = "All-in-One";
              reset_unmatched_scores.enabled = true;
              min_format_score = 0;
              upgrade = {
                allowed = true;
                until_quality = "Bluray-2160p";
                until_score = 10000;
              };
              qualities = allInOneQualities;
            }
            {
              trash_id = sonarrAnimeTrashId; # [Anime] Remux-1080p
              reset_unmatched_scores.enabled = true;
            }
          ];
          custom_format_groups = {
            # Skip Language: Not Original (-10000) so Portuguese-dubbed TV releases aren't banned.
            skip = [ "74aff4168620ed49dcc67e92b2c2a5b4" ]; # [Optional] Language Profiles
            add = [
              {
                # Exclude Bad Dual Groups (-10000 bans Brazilian dual-audio groups).
                trash_id = "59c3af66780d08332fdc64e68297098f"; # [Unwanted] Unwanted Formats
                exclude = [ "32b367365729d530ca1c124a0b180c64" ]; # Bad Dual Groups
              }
              {
                # Prevent Dolby Vision Profile 5 without HDR10 fallback on non-DV Jellyfin clients.
                trash_id = "d776a1ea912a117d66d83b880ff2055d"; # [HDR Formats] DV (w/o HDR fallback)
              }
            ];
          };
          custom_formats = [ (mkPtBrCustomFormat sonarrAnimeTrashId) ];
        };
      };
    };
  };

  virtualisation.oci-containers.containers = {
    torrent-indexer-valkey = {
      image = torrentIndexerValkeyRef;
      dependsOn = [ "gluetun" ];
      extraOptions = [
        "--network=container:${cfg.services.gluetun.network.name}"
        "--memory=256m"
      ];
      user = "${toString config.users.users.torrent-indexer-valkey.uid}:${toString config.users.groups.torrent-indexer-valkey.gid}";
    };

    torrent-indexer = {
      image = torrentIndexerRef;
      # Share gluetun's network namespace (like FlareSolverr): outbound traffic
      # goes through the VPN, FlareSolverr is reachable on 127.0.0.1, and
      # torrent-indexer-valkey serves the Redis cache on 127.0.0.1:6379.
      dependsOn = [
        "gluetun"
        "torrent-indexer-valkey"
      ];
      extraOptions = [ "--network=container:${cfg.services.gluetun.network.name}" ];
      user = "${toString config.users.users.torrent-indexer.uid}:${toString config.users.groups.torrent-indexer.gid}";
      environment = {
        # 8080 is taken by qBittorrent inside the shared namespace; the host
        # publishes this port through gluetun.
        PORT = toString torrentIndexer.port;
        # Same netns as FlareSolverr: use the in-container listen port, not the host publish.
        FLARESOLVERR_ADDRESS = "http://127.0.0.1:${toString flaresolverr.internalPort}";
        # Each pooled session keeps a Chromium (~400 MB) open; the default is 5.
        FLARESOLVERR_POOL_SIZE = "1";
        # Fall back to the page title when a magnet link lacks a dn= display name.
        FALLBACK_TITLE_ENABLED = "true";
      };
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
        install -Dm644 ${./extto.yml} /var/lib/prowlarr/Definitions/Custom/extto.yml
      '';
      serviceConfig = servarrHardening // {
        PrivateUsers = true;
        EnvironmentFile = envFile;
      };
    };
    recyclarr = {
      after = [
        "radarr.service"
        "sonarr.service"
        "sops-install-secrets.service"
      ];
      wants = [
        "radarr.service"
        "sonarr.service"
      ];
      # The module generates only config.yml; the pt-BR custom format needs a
      # settings.yml and its JSON alongside it. Upstream nixpkgs leaves
      # /var/lib/recyclarr 0755 and config.yml (with substituted API keys) 0644,
      # so lock down the directory mode, umask, and any pre-existing config.yml.
      preStart = lib.mkAfter ''
        chmod 0600 /var/lib/recyclarr/config.yml
        install -Dm600 ${recyclarrSettings} /var/lib/recyclarr/settings.yml
        install -Dm600 ${ptBrFormat} /var/lib/recyclarr/${ptBrDir}/${ptBrId}.json

        anyLanguage=/var/lib/recyclarr/${radarrAnyLanguageDir}
        # Seed or repair the provider skeleton so `recyclarr list` accepts
        # settings.yml, without wiping existing profiles before fetch.
        mkdir -p "$anyLanguage/quality-profiles"
        install -Dm600 ${radarrAnyLanguageMeta} "$anyLanguage/metadata.json"

        ${lib.getExe config.services.recyclarr.package} list quality-profiles radarr --raw > /dev/null

        guideProfiles=/var/lib/recyclarr/resources/trash-guides/git/official/docs/json/radarr/quality-profiles
        if [ ! -d "$guideProfiles" ]; then
          echo "recyclarr preStart: missing TRaSH guide dir $guideProfiles" >&2
          exit 1
        fi

        staging=$(mktemp -d /var/lib/recyclarr/.radarr-any-language.XXXXXX)
        trap 'rm -rf "$staging"' EXIT
        mkdir -p "$staging/quality-profiles"
        install -Dm600 ${radarrAnyLanguageMeta} "$staging/metadata.json"

        shopt -s nullglob
        rewritten=0
        for profile in "$guideProfiles"/*.json; do
          ${lib.getExe pkgs.jq} '.language = "Any"' "$profile" > "$staging/quality-profiles/${"$"}{profile##*/}"
          rewritten=$((rewritten + 1))
        done
        if [ "$rewritten" -eq 0 ]; then
          echo "recyclarr preStart: no Radarr quality profile JSONs found in $guideProfiles" >&2
          exit 1
        fi

        rm -rf "$anyLanguage.old"
        if [ -e "$anyLanguage" ]; then
          mv "$anyLanguage" "$anyLanguage.old"
        fi
        mv "$staging" "$anyLanguage"
        rm -rf "$anyLanguage.old"
      '';
      serviceConfig = {
        StateDirectoryMode = "0700";
        UMask = "0077";
      };
    };
    "podman-torrent-indexer-valkey" = {
      bindsTo = [ "podman-gluetun.service" ];
      partOf = [ "podman-gluetun.service" ];
      preStart = "${podmanBin} image exists ${torrentIndexerValkeyRef} || ${torrentIndexerValkeyImage} | ${podmanBin} load";
    };
    "podman-torrent-indexer" = {
      after = [ "podman-flaresolverr.service" ];
      wants = [ "podman-flaresolverr.service" ];
      bindsTo = [ "podman-gluetun.service" ];
      partOf = [ "podman-gluetun.service" ];
      # torrent-indexer calls FlareSolverr FillSessionPool() once at startup and
      # disables FlareSolverr permanently if Chromium is not yet listening.
      preStart = ''
        ${podmanBin} image exists ${torrentIndexerRef} || ${torrentIndexerImage} | ${podmanBin} load
        i=0
        while [ "$i" -lt 30 ]; do
          if ${lib.getExe pkgs.curl} -fsS --max-time 2 http://127.0.0.1:${toString flaresolverr.port}/ >/dev/null 2>&1; then
            break
          fi
          i=$((i + 1))
          ${lib.getExe' pkgs.coreutils "sleep"} 1
        done
      '';
    };
  };
}
