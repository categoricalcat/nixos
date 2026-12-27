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
    bitmagnet
    radarr
    sonarr
    readarr
    lidarr
    seerr
    ;
  secretNames = [
    "prowlarr"
    "radarr"
    "sonarr"
    "lidarr"
    "readarr"
  ];

  # Prowlarr validates the BitMagnet indexer against its live Torznab endpoint.
  reconcileUnits = map (name: "${name}.service") (secretNames ++ [ "podman-bitmagnet" ]);

  # Single source of truth for *arr app endpoints and root folders shared by
  # arr-reconcile and the host-bound media-audit / media-rm CLI wrappers.
  commonMediaManagement = {
    copyUsingHardlinks = true;
    deleteEmptyFolders = true;
  };

  appSpecs = {
    radarr = {
      url = "http://127.0.0.1:${toString radarr.port}";
      apiVersion = "v3";
      itemEndpoint = "movie";
      libraryName = "movies";
      rootFolder = "${mediaDir}/movies";
      categoryField = "movieCategory";
      category = "radarr";
      mediaManagement = commonMediaManagement // {
        autoUnmonitorPreviouslyDownloadedMovies = true;
      };
    };
    sonarr = {
      url = "http://127.0.0.1:${toString sonarr.port}";
      apiVersion = "v3";
      itemEndpoint = "series";
      libraryName = "tv";
      rootFolder = "${mediaDir}/tv";
      categoryField = "tvCategory";
      category = "tv-sonarr";
      mediaManagement = commonMediaManagement // {
        autoUnmonitorPreviouslyDownloadedEpisodes = true;
      };
    };
    readarr = {
      url = "http://127.0.0.1:${toString readarr.port}";
      apiVersion = "v1";
      itemEndpoint = "author";
      libraryName = "books";
      rootFolder = "${mediaDir}/books";
      # Readarr inherited Lidarr's MusicCategory field name in QBittorrentSettings.
      categoryField = "musicCategory";
      category = "readarr";
      mediaManagement = commonMediaManagement // {
        autoUnmonitorPreviouslyDownloadedBooks = true;
      };
      # Include Portuguese alongside English and drop default 350 popularity
      # floor that hides non-mainstream and pt-BR authors.
      metadataProfiles = [
        {
          name = "Standard";
          minPopularity = 10;
          skipMissingDate = true;
          skipMissingIsbn = false;
          skipPartsAndSets = true;
          skipSeriesSecondary = false;
          allowedLanguages = "eng, por, null";
          minPages = 0;
          ignored = [ ];
        }
      ];
      # Upgrade eBooks up to EPUB (and audiobooks up to M4B/FLAC) while keeping
      # text and spoken profiles distinct so Readarr never cross-upgrades them.
      qualityProfiles = [
        {
          name = "eBook";
          upgradeAllowed = true;
          cutoff = "EPUB";
          allowed = [
            "EPUB"
            "AZW3"
            "MOBI"
            "PDF"
          ];
        }
        {
          name = "Spoken";
          upgradeAllowed = true;
          cutoff = "M4B";
          allowed = [
            "FLAC"
            "M4B"
            "MP3"
          ];
        }
      ];
      naming = {
        renameBooks = true;
        replaceIllegalCharacters = true;
        authorFolderFormat = "{Author Name}";
        # Readarr rejects formats without PartNumber; it renders only for multi-part books.
        standardBookFormat = "{Book Title} ({Release Year})/{Author Name} - {Book Title}{ (PartNumber)}";
      };
    };
    lidarr = {
      url = "http://127.0.0.1:${toString lidarr.port}";
      apiVersion = "v1";
      itemEndpoint = "artist";
      libraryName = "music";
      rootFolder = "${mediaDir}/music";
      categoryField = "musicCategory";
      category = "music";
      mediaManagement = commonMediaManagement // {
        autoUnmonitorPreviouslyDownloadedTracks = true;
      };
      # Expand default Studio-only Album filter so EPs, Live, Compilations,
      # Soundtracks, Remixes, Demos, and Mixtapes appear while skipping 1-track
      # Single clutter.
      metadataProfiles = [
        {
          name = "Standard";
          primaryAlbumTypes = [
            "Album"
            "EP"
          ];
          secondaryAlbumTypes = [
            "Studio"
            "Live"
            "Compilation"
            "Soundtrack"
            "Remix"
            "Demo"
            "Mixtape/Street"
          ];
          releaseStatuses = [ "Official" ];
        }
      ];
      # Lossless-preferred profile with high-quality lossy fallback, matching
      # soularr.ini's allowed_filetypes (FLAC 24/16 -> MP3 320/V0 / AAC 320).
      qualityProfiles = [
        {
          name = "All-in-One";
          upgradeAllowed = true;
          cutoff = "FLAC";
          allowed = [
            "FLAC 24bit"
            "ALAC 24bit"
            "FLAC"
            "ALAC"
            "MP3-320"
            "MP3-VBR-V0"
            "AAC-320"
            "AAC-VBR"
          ];
        }
      ];
      # Organize imported tracks into per-album folders so Jellyfin and slskd
      # shares see distinct albums instead of a flat artist directory.
      naming = {
        renameTracks = true;
        replaceIllegalCharacters = true;
        artistFolderFormat = "{Artist Name}";
        standardTrackFormat = "{Album Title} ({Release Year})/{Artist Name} - {Album Title} - {track:00} - {Track Title}";
        multiDiscTrackFormat = "{Album Title} ({Release Year})/{Medium Format} {medium:00}/{Artist Name} - {Album Title} - {track:00} - {Track Title}";
      };
    };
  };

  # Prowlarr's FlareSolverr proxy is a zero-cost pass-through unless a response
  # matches CloudFlareDetectionService.IsCloudflareProtected (403/503 challenge),
  # so every remote public indexer defaults to flaresolverr = true while local
  # loopback indexers (BitMagnet, Torrent-Indexer BR) opt out explicitly.
  mkCardigann =
    {
      name,
      definitionName,
      flaresolverr ? true,
      required ? false,
    }:
    {
      inherit
        name
        definitionName
        flaresolverr
        required
        ;
      implementation = "Cardigann";
    };

  mkNativeIndexer = name: {
    inherit name;
    implementation = name;
    flaresolverr = true;
    required = true;
  };

  # Declarative public/local Prowlarr indexers: local services, custom YAMLs
  # (installed under Definitions/Custom/), and compiled native C# definitions
  # are required even offline; upstream Cardigann definitions sync from
  # indexers.prowlarr.com and are skipped cleanly when offline (e.g. arr-vm).
  prowlarrIndexers = [
    {
      name = "BitMagnet";
      implementation = "Torznab";
      schemaName = "Generic Torznab";
      flaresolverr = false;
      required = true;
      fields = {
        baseUrl = "http://127.0.0.1:${toString bitmagnet.port}/torznab";
        apiPath = "/api";
      };
    }
    (mkCardigann {
      name = "Torrent-Indexer BR";
      definitionName = "torrent-indexer";
      flaresolverr = false;
      required = true;
    })
    (mkCardigann {
      name = "EXT Torrents";
      definitionName = "extto";
      required = true;
    })
    (mkNativeIndexer "Knaben")
    (mkNativeIndexer "SubsPlease")
    (mkNativeIndexer "TorrentsCSV")
    (mkCardigann {
      name = "YTS";
      definitionName = "yts";
    })
    (mkCardigann {
      name = "nekoBT";
      definitionName = "nekobt";
    })
    (mkCardigann {
      name = "Internet Archive";
      definitionName = "internetarchive";
    })
    (mkCardigann {
      name = "Shana Project";
      definitionName = "shanaproject";
    })
    (mkCardigann {
      name = "Nipponsei";
      definitionName = "nipponsei";
    })
    (mkCardigann {
      name = "showRSS";
      definitionName = "showrss";
    })
    (mkCardigann {
      name = "PandaCD";
      definitionName = "pandacd";
    })
    (mkCardigann {
      name = "1337x";
      definitionName = "1337x";
    })
    (mkCardigann {
      name = "Uindex";
      definitionName = "uindex";
    })
    (mkCardigann {
      name = "TorrentDownload";
      definitionName = "torrentdownload";
    })
    (mkCardigann {
      name = "Torrent Downloads";
      definitionName = "torrentdownloads";
    })
  ];

  # Explicitly pruned indexers removed upstream or broken live:
  # - eztv / eztvl: removed upstream 2026-12-27 as malware (Jackett@b1ef9a67)
  # - ebookbay: ebb.la fails TLS RemoteCertificateNameMismatch
  # - filemood: hard HTTP 429 Cloudflare Turnstile (unintercepted by FlareSolverr)
  removedProwlarrIndexers = [
    "eztv"
    "eztvl"
    "ebookbay"
    "filemood"
  ];

  arrTargets = (pkgs.formats.json { }).generate "arr-reconcile-targets.json" {
    prowlarrUrl = "http://127.0.0.1:${toString prowlarr.port}";
    prowlarrDomain = prowlarr.domain;
    flaresolverrUrl = "http://127.0.0.1:${toString flaresolverr.port}/";
    inherit prowlarrIndexers removedProwlarrIndexers;
    qbittorrent = {
      host = "127.0.0.1";
      inherit (qbittorrent) port;
      useSsl = false;
      urlBase = "";
    };
    apps = lib.mapAttrs (
      _: spec:
      removeAttrs spec [
        "itemEndpoint"
        "libraryName"
      ]
    ) appSpecs;
  };

  # Non-secret CLI config: embeds only loopback URLs, media paths, and runtime
  # secret file paths (never secret contents).
  mediaCliConfig = (pkgs.formats.json { }).generate "arr-media-cli-config.json" (
    {
      inherit mediaDir;
      downloadsCompleteDir = "${mediaDir}/downloads/complete";
      downloadsSoulseekDir = "${mediaDir}/downloads/soulseek";
      qbittorrentUrl = "http://127.0.0.1:${toString qbittorrent.port}";
      libraries =
        lib.mapAttrsToList (app: spec: {
          inherit app;
          name = spec.libraryName;
          path = spec.rootFolder;
        }) appSpecs
        ++ [
          {
            name = "podcasts";
            path = "${mediaDir}/podcasts";
          }
        ];
      apps = lib.mapAttrs (name: spec: {
        inherit (spec)
          url
          apiVersion
          itemEndpoint
          rootFolder
          ;
        apiKeyFile = config.sops.secrets."arr/${name}_api_key".path;
      }) appSpecs;
    }
    // lib.optionalAttrs config.services.seerr.enable {
      seerr = {
        url = "http://127.0.0.1:${toString seerr.port}";
        settingsPath = "${lib.removeSuffix "/" config.services.seerr.configDir}/settings.json";
      };
    }
  );

  mediaCliPackage =
    pkgs.runCommandLocal "arr-media-cli"
      {
        nativeBuildInputs = [ pkgs.makeWrapper ];
      }
      ''
        mkdir -p "$out/bin"
        makeWrapper ${lib.getExe' cfg.package "media-audit"} "$out/bin/media-audit" \
          --add-flags ${lib.escapeShellArg "${mediaCliConfig}"}
        makeWrapper ${lib.getExe' cfg.package "media-rm"} "$out/bin/media-rm" \
          --add-flags ${lib.escapeShellArg "${mediaCliConfig}"}
      '';
in
{
  config = lib.mkIf cfg.enable {
    yi.services.arr.cliPackage = mediaCliPackage;

    sops.secrets = lib.genAttrs (map (name: "arr/${name}_api_key") secretNames) (_: {
      restartUnits = [ "arr-reconcile.service" ];
    });

    systemd.services.arr-reconcile = {
      description = "Reconcile Prowlarr and *arr loopback wiring, clients, indexers, and root folders";
      after = reconcileUnits;
      wants = reconcileUnits;
      wantedBy = [ "multi-user.target" ];
      restartTriggers = [
        arrTargets
        cfg.package
      ];
      # Node.js JIT needs writable executable mappings, and its fs layer
      # chowns (@chown sits outside @system-service; same exception as
      # seerr and the servarr units).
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
