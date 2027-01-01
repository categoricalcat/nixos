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
    gluetun
    bitmagnet
    readarr
    seerr
    ;
  specCatalog = import ./app-specs.nix;
  appOrder = lib.filter (name: name != "readarr" || readarr.enable) specCatalog.order;
  secretNames = [ "prowlarr" ] ++ appOrder;

  # Prowlarr validates the BitMagnet indexer against its live Torznab endpoint.
  reconcileUnits = map (name: "${name}.service") (secretNames ++ [ "podman-bitmagnet" ]);

  # Single source of truth for *arr app endpoints and root folders shared by
  # arr-reconcile and the host-bound media-audit / media-rm CLI wrappers.
  commonMediaManagement = {
    copyUsingHardlinks = true;
    deleteEmptyFolders = true;
  };

  appExtras = {
    radarr = { };
    sonarr = { };
    readarr = {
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

  allApps = lib.mapAttrs (
    name: spec:
    {
      url = "http://127.0.0.1:${toString cfg.services.${name}.port}";
      inherit (spec)
        apiVersion
        itemEndpoint
        libraryName
        categoryField
        category
        ;
      rootFolder = "${mediaDir}/${spec.libraryName}";
      mediaManagement = commonMediaManagement // {
        ${spec.unmonitorKey} = true;
      };
    }
    // appExtras.${name}
  ) specCatalog.specs;
  appSpecs = lib.filterAttrs (name: _: name != "readarr" || readarr.enable) allApps;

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
  localProwlarrIndexers = [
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
  ];

  remoteProwlarrIndexers = [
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

  removedProwlarrApps = lib.filter (name: !builtins.hasAttr name appSpecs) specCatalog.order;

  arrTargets = (pkgs.formats.json { }).generate "arr-reconcile-targets.json" {
    prowlarrUrl = "http://127.0.0.1:${toString prowlarr.port}";
    prowlarrDomain = prowlarr.domain;
    flaresolverrUrl = "http://127.0.0.1:${toString flaresolverr.port}/";
    inherit removedProwlarrApps removedProwlarrIndexers;
    prowlarrIndexers =
      localProwlarrIndexers ++ lib.optionals (!cfg.localIndexersOnly) remoteProwlarrIndexers;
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
        lib.mapAttrsToList (
          app: spec:
          {
            name = spec.libraryName;
            path = spec.rootFolder;
          }
          // lib.optionalAttrs (builtins.hasAttr app appSpecs) { inherit app; }
        ) allApps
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

  metrics = cfg.metricsDir;
  credentials = map (name: "${name}:${config.sops.secrets."arr/${name}_api_key".path}") secretNames;
  reconcile = "${lib.getExe' cfg.package "arr-reconcile"} ${arrTargets}";
  catalog = cfg.services.jellyfin;
  metricJobs = {
    audit.command = "${lib.getExe' mediaCliPackage "media-audit"} --metrics";
    drift = {
      command = ''${reconcile} "$CREDENTIALS_DIRECTORY" --dry-run'';
      load = credentials;
    };
  }
  //
    lib.optionalAttrs
      (catalog.metricsCredential != null && catalog.port != null && config.services.seerr.enable)
      {
        catalog = {
          command = "${lib.getExe' mediaCliPackage "media-audit"} --catalog ${toString catalog.port}";
          load = [
            "jellyfin:${catalog.metricsCredential}"
            "seerr:${lib.removeSuffix "/" config.services.seerr.configDir}/settings.json"
          ];
        };
      };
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

    systemd = {
      paths.arr-sync-check = {
        wantedBy = [ "multi-user.target" ];
        pathConfig.PathChanged = "/var/lib/arr-reconcile/sync.json";
      };
      timers = lib.mkIf (metrics != null) (
        lib.mapAttrs' (
          name: _:
          lib.nameValuePair "arr-${name}" {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              # OnBootSec has already elapsed during a switch, so a failing job would fail activation.
              OnActiveSec = "5min";
              OnUnitInactiveSec = if name == "audit" then "12h" else "15min";
            };
          }
        ) metricJobs
      );
      tmpfiles.rules = lib.optional (metrics != null) "d ${toString metrics} 0755 root root - -";
      services = lib.mkMerge [
        (lib.mkIf (metrics != null) (
          lib.mapAttrs' (
            name: job:
            lib.nameValuePair "arr-${name}" {
              description = "Publish aggregate Arr ${name} metrics";
              after = [ "arr-reconcile.service" ] ++ lib.optional (name == "audit") "podman-qbittorrent.service";
              serviceConfig = {
                Type = "oneshot";
                TimeoutStartSec = "30min";
                Nice = 15;
                IOSchedulingClass = "idle";
                NoNewPrivileges = true;
                PrivateTmp = true;
                ProtectHome = true;
                ProtectSystem = "strict";
                LoadCredential = job.load or [ ];
                IPAddressDeny = "any";
                # qBittorrent shares gluetun's netns, so DNAT rewrites 127.0.0.1 -> gluetun IP before cgroup egress.
                IPAddressAllow =
                  if name == "audit" then
                    [
                      "localhost"
                      "${gluetun.network.ipv4.host}/32"
                    ]
                  else
                    "localhost";
                ReadWritePaths = [ metrics ];
                StateDirectory = "arr-${name}";
                StateDirectoryMode = "0700";
              };
              enableStrictShellChecks = true;
              script = ''
                out=${lib.escapeShellArg "${metrics}/arr-${name}.prom"}
                tmp=$(mktemp "$out.XXXXXXXX")
                trap 'rm -f "$tmp"' EXIT
                ${lib.optionalString (name == "audit") ''
                  for _ in $(seq 1 30); do
                    if ${lib.getExe pkgs.curl} -fsS --max-time 2 http://127.0.0.1:${toString qbittorrent.port}/api/v2/app/webapiVersion >/dev/null 2>&1; then
                      break
                    fi
                    sleep 2
                  done
                ''}
                status=0
                ${job.command} > "$STATE_DIRECTORY/output" || status=$?
                ${lib.getExe' pkgs.gawk "awk"} '/^arr_[a-z_]+(\{[a-z]+="[a-z]+"\})? [0-9]+([.][0-9]+)?$/ {print}' "$STATE_DIRECTORY/output" > "$tmp"
                ${lib.optionalString (name == "audit") ''
                  if [ -f /var/lib/bitmagnet-prune/size ]; then
                    ${lib.getExe' pkgs.gawk "awk"} '/^arr_bitmagnet_database_bytes [0-9]+$/' /var/lib/bitmagnet-prune/size >> "$tmp"
                  fi
                ''}
                if [ "$status" -eq 0 ] && [ -s "$tmp" ]; then
                  echo "arr_${name}_last_success_seconds $(date +%s)" >> "$tmp"
                else
                  status=1
                fi
                echo "arr_${name}_failed $status" >> "$tmp"
                chmod 0644 "$tmp"
                mv "$tmp" "$out"
                exit "$status"
              '';
            }
          ) metricJobs
        ))
        {
          arr-sync-check = {
            description = "Confirm Prowlarr sync and downstream convergence";
            after = [ "arr-reconcile.service" ];
            environment.ARR_SYNC_DIR = "/var/lib/arr-reconcile";
            serviceConfig = {
              Type = "oneshot";
              LoadCredential = credentials;
              TimeoutStartSec = "8min";
              ExecStart = "${reconcile} %d --verify-sync";
              ProtectSystem = "strict";
              ProtectHome = true;
              NoNewPrivileges = true;
              PrivateTmp = true;
              IPAddressDeny = "any";
              IPAddressAllow = "localhost";
            };
          };
          arr-reconcile = {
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
                StateDirectory = "arr-reconcile";
                StateDirectoryMode = "0700";
                TimeoutStartSec = "10min";
                ExecStart = "${reconcile} %d";

                IPAddressDeny = "any";
                IPAddressAllow = "localhost";
                LoadCredential = credentials;
              };
          };
        }
      ];
    };
  };
}
