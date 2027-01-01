{ pkgs }:
let
  inherit (pkgs) lib;
  dashLib = import ./lib.nix;

  units = suffix: names: lib.concatMapStringsSep "|" (name: "${name}[.]${suffix}") names;

  nativeDaemons =
    lib.splitString " " "jellyfin radarr sonarr lidarr bazarr prowlarr seerr digarr"
    ++ lib.optional ((import ../../../../addresses.nix).hosts.yifuwuqi.services ? readarr) "readarr";
  nativeOneshots = lib.splitString " " "jellyfin-reconcile arr-reconcile arr-sync-check arr-audit arr-drift digarr-reconcile bitmagnet-prune qbittorrent-trackers recyclarr soularr restart-gluetun";
  containerNames = lib.splitString " " "gluetun qbittorrent slskd flaresolverr torrent-indexer torrent-indexer-valkey bitmagnet bitmagnet-db pinepods pinepods-db pinepods-valkey";
  containerServices = map (name: "podman-${name}") containerNames;
  allServices = nativeDaemons ++ containerServices ++ nativeOneshots;
  nativeDaemonUnits = units "service" nativeDaemons;
  daemonUnits = units "service" (nativeDaemons ++ containerServices);
  allUnits = units "service" allServices;
  mediaContainers = lib.concatStringsSep "|" containerNames;
  mediaTimers = units "timer" [
    "arr-audit"
    "arr-drift"
    "recyclarr"
    "soularr"
    "bitmagnet-prune"
    "qbittorrent-trackers"
    "restart-gluetun"
  ];
  host = "yifuwuqi";

  # cAdvisor labels plain systemd cgroups by `id` only; derive `name` so
  # legends and Loki links match the systemd exporter's series.
  byNativeUnit =
    expr: "sum by (name) (label_replace(${expr}, \"name\", \"$1\", \"id\", \"/system.slice/(.+)\"))";
  nativeCgroups = "{host=\"${host}\", id=~\"/system.slice/(${nativeDaemonUnits})\"}";

  # Values follow mkStateTimeline's mappings; inactive is 0.
  unitState = lib.concatStringsSep " + " (
    lib.mapAttrsToList
      (
        state: value:
        "${toString value} * sum by (name) (node_systemd_unit_state{host=\"${host}\", state=\"${state}\", name=~\"${daemonUnits}\"})"
      )
      {
        active = 1;
        failed = 2;
        activating = 3;
        deactivating = 4;
      }
  );

  # Every app prints its own level token and journald priority is always info,
  # while Loki's detected_level leaves most of these formats "unknown".
  logLevels = {
    error = {
      color = "red";
      tokens = "ERROR|ERR|FATAL|FTL|PANIC|CRITICAL|Error|Fatal|error\\]|fatal\\]";
    };
    warn = {
      color = "orange";
      tokens = "WARNING|WARN|WRN|Warn|warn\\]";
    };
    info = {
      color = "green";
      tokens = "INFO|INF|LOG|Info|info\\]";
    };
    debug = {
      color = "blue";
      tokens = "DEBUG|DBG|TRACE|TRC|Debug|Trace|debug\\]|trace\\]";
    };
  };
  levelNames = lib.attrNames logLevels;
  levelPattern = lib.concatStringsSep "|" (
    lib.mapAttrsToList (level: { tokens, ... }: "(?P<${level}>${tokens})") logLevels
  );
  levelTemplate =
    lib.concatMapStrings (level: "{{if .${level}}}${level}{{end}}") levelNames
    + "{{if not (or ${lib.concatMapStringsSep " " (level: ".${level}") levelNames})}}other{{end}}";

  # qBittorrent logs a usable WebUI password on start and Readarr logs indexer
  # URLs with their API key; keep both off the board.
  mediaLogs = lib.concatStringsSep " " [
    "{host=\"${host}\", unit=~\"$unit\"}"
    "!= `temporary password`"
    "| decolorize"
    "| line_format `{{regexReplaceAll \"(?i)api_?key=[0-9a-z]+\" __line__ \"apikey=REDACTED\"}}`"
    "| regexp `^.{0,90}?(?:^|[\\[\\s|])(?:${levelPattern})(?:[\\]\\s|:\\[]|$)`"
    "| label_format level=`${levelTemplate}`"
    "| drop detected_level, ${lib.concatStringsSep ", " levelNames}"
  ];

  mkLogCountStat =
    level: y: thresholds:
    dashLib.onLoki "instant" (
      dashLib.mkStat {
        title = "Log ${level} lines (1h)";
        expr = "sum(count_over_time(${mediaLogs} | level=\"${level}\" [1h])) or vector(0)";
        gridPos = dashLib.mkGridPos 0 y 4 4;
        legendFormat = level;
        inherit thresholds;
      }
    );
in
dashLib.mkDashboard {
  uid = "arr-media";
  title = "Arr & Media Stack";
  # Each refresh re-parses the selected log range in Loki.
  refresh = "30s";
  templating = [
    (dashLib.mkCustomVariable "unit" "Log service" (map (name: "${name}.service") allServices))
    (dashLib.mkCustomVariable "level" "Log level" (levelNames ++ [ "other" ]))
    {
      name = "search";
      label = "Log search (regex)";
      type = "textbox";
      query = "";
    }
  ];
  panels =
    dashLib.mkStatRow [
      {
        title = "Media & Arr Units Active";
        expr = "count(node_systemd_unit_state{host=\"${host}\", state=\"active\", name=~\"${allUnits}\"} == 1) or vector(0)";
        legendFormat = "Active";
      }
      {
        title = "Media & Arr Units Failed";
        expr = "count(node_systemd_unit_state{host=\"${host}\", state=\"failed\", name=~\"${allUnits}\"} == 1) or vector(0)";
        legendFormat = "Failed";
        thresholds = dashLib.alertThresholds;
      }
      {
        title = "Containers OOM-Killed (24h)";
        expr = "sum(increase(container_oom_events_total{host=\"${host}\", name=~\"${mediaContainers}\"}[24h])) or vector(0)";
        legendFormat = "OOM";
        thresholds = dashLib.alertThresholds;
      }
      {
        title = "Jellyfin Metrics Target";
        expr = "up{host=\"${host}\", job=\"jellyfin\"}";
        legendFormat = "Jellyfin";
        mappings = dashLib.mkValueMappings {
          "0" = {
            color = "red";
            text = "Down";
          };
          "1" = {
            color = "green";
            text = "Up";
          };
        };
      }
      {
        title = "Total Media Storage";
        expr = "node_disk_path_bytes{host=\"${host}\", path=\"/persist/media\"}";
        legendFormat = "Media";
        unit = "bytes";
      }
      {
        title = "Media Filesystem Used";
        expr = "100 * (1 - node_filesystem_avail_bytes{host=\"${host}\", mountpoint=\"/\"} / node_filesystem_size_bytes{host=\"${host}\", mountpoint=\"/\"})";
        legendFormat = "Used";
        unit = "percent";
        thresholds = dashLib.mkThresholdSteps {
          orange = 80;
          red = 90;
        };
      }
    ]
    ++ [
      (mkLogCountStat "error" 4 (
        dashLib.mkThresholdSteps {
          orange = 1;
          red = 100;
        }
      ))
      (mkLogCountStat "warn" 8 (dashLib.mkThresholdSteps { orange = 100; }))
      (dashLib.onLoki "range" (
        dashLib.mkTimeseries {
          title = "Log Lines by Level";
          expr = "sum by (level) (count_over_time(${mediaLogs} [$__auto]))";
          gridPos = dashLib.mkGridPos 4 4 10 8;
          legendFormat = "{{level}}";
          unit = "short";
          overrides = lib.mapAttrsToList (level: spec: {
            matcher = {
              id = "byName";
              options = level;
            };
            properties = [
              {
                id = "color";
                value = {
                  mode = "fixed";
                  fixedColor = spec.color;
                };
              }
            ];
          }) logLevels;
        }
      ))
      (dashLib.onLoki "range" (
        dashLib.mkTimeseries {
          title = "Error Lines by Service";
          expr = "sum by (unit) (count_over_time(${mediaLogs} | level=\"error\" [$__auto]))";
          gridPos = dashLib.mkGridPos 14 4 10 8;
          legendFormat = "{{unit}}";
          unit = "short";
          links = [
            (dashLib.mkLokiDataLink {
              inherit host;
              unit = "\${__field.labels.unit}";
            })
          ];
        }
      ))
      (dashLib.mkLogs {
        title = "Recent Errors (excluding torrent-indexer peer lookups)";
        # torrent-indexer logs 500ms UDP tracker scrape timeouts per dead
        # infohash, which would fill the panel; the counts still include them.
        expr = "${mediaLogs} | level=\"error\" !~ `Failed to get leechers and seeders`";
        gridPos = dashLib.mkGridPos 0 12 24 10;
        maxLines = 200;
      })
      (dashLib.mkStateTimeline {
        title = "Service & Container State";
        expr = unitState;
        gridPos = dashLib.mkGridPos 0 22 24 14;
        legendFormat = "{{name}}";
        links = dashLib.defaultLokiLinks;
      })
      (dashLib.mkTimeseries {
        title = "Jellyfin HTTP Request Rate (by status)";
        expr = "sum by (code) (rate(http_requests_received_total{host=\"${host}\", job=\"jellyfin\"}[5m]))";
        gridPos = dashLib.mkGridPos 0 36 8 8;
        legendFormat = "HTTP {{code}}";
        unit = "reqps";
        links = [
          (dashLib.mkLokiDataLink {
            inherit host;
            unit = "jellyfin.service";
          })
        ];
      })
      (dashLib.mkTimeseries {
        title = "Jellyfin HTTP p95 Latency";
        expr = "histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{host=\"${host}\", job=\"jellyfin\"}[5m])))";
        gridPos = dashLib.mkGridPos 8 36 8 8;
        legendFormat = "p95";
        unit = "s";
      })
      (dashLib.mkTimeseries {
        title = "Jellyfin In-Flight Requests";
        expr = "sum(http_requests_in_progress{host=\"${host}\", job=\"jellyfin\"})";
        gridPos = dashLib.mkGridPos 16 36 8 8;
        legendFormat = "In-flight";
      })
      (dashLib.mkTimeseries {
        title = "Native Services: CPU";
        expr = byNativeUnit "rate(container_cpu_usage_seconds_total${nativeCgroups}[5m])";
        gridPos = dashLib.mkGridPos 0 44 8 8;
        legendFormat = "{{name}}";
        unit = "cores";
        links = dashLib.defaultLokiLinks;
      })
      (dashLib.mkTimeseries {
        title = "Native Services: Memory";
        expr = byNativeUnit "container_memory_working_set_bytes${nativeCgroups}";
        gridPos = dashLib.mkGridPos 8 44 8 8;
        legendFormat = "{{name}}";
        unit = "bytes";
        links = dashLib.defaultLokiLinks;
      })
      (dashLib.mkTimeseries {
        title = "Native Services: Network";
        expr = "sum by (name) (rate(systemd_service_ip_ingress_bytes{host=\"${host}\", name=~\"${nativeDaemonUnits}\"}[5m]) + rate(systemd_service_ip_egress_bytes{host=\"${host}\", name=~\"${nativeDaemonUnits}\"}[5m]))";
        gridPos = dashLib.mkGridPos 16 44 8 8;
        legendFormat = "{{name}}";
        unit = "Bps";
        links = dashLib.defaultLokiLinks;
      })
      (dashLib.mkTimeseries {
        title = "Media Containers: CPU";
        expr = "sum by (name) (rate(container_cpu_usage_seconds_total{host=\"${host}\", name=~\"${mediaContainers}\"}[5m]))";
        gridPos = dashLib.mkGridPos 0 52 8 8;
        legendFormat = "{{name}}";
        unit = "cores";
      })
      (dashLib.mkTimeseries {
        title = "Media Containers: Memory";
        expr = "sum by (name) (container_memory_working_set_bytes{host=\"${host}\", name=~\"${mediaContainers}\"})";
        gridPos = dashLib.mkGridPos 8 52 8 8;
        legendFormat = "{{name}}";
        unit = "bytes";
      })
      (dashLib.mkTimeseries {
        title = "Media Containers: Network (VPN & Downloads)";
        expr = "sum by (name) (rate(container_network_receive_bytes_total{host=\"${host}\", name=~\"${mediaContainers}\"}[5m]) + rate(container_network_transmit_bytes_total{host=\"${host}\", name=~\"${mediaContainers}\"}[5m]))";
        gridPos = dashLib.mkGridPos 16 52 8 8;
        legendFormat = "{{name}}";
        unit = "Bps";
      })
      (dashLib.mkTimeseries {
        title = "Media & Arr Unit Restarts (24h)";
        expr = "sum by (name) (increase(systemd_service_restart_total{host=\"${host}\", name=~\"${allUnits}\"}[24h])) > 0";
        gridPos = dashLib.mkGridPos 0 60 8 8;
        legendFormat = "{{name}}";
        links = dashLib.defaultLokiLinks;
      })
      (dashLib.mkTable {
        title = "Media Storage Breakdown";
        expr = "node_disk_path_bytes{host=\"${host}\", path=~\"/persist/media/.*\"}";
        gridPos = dashLib.mkGridPos 8 60 8 8;
        transformations = [
          {
            id = "organize";
            options = {
              excludeByName = {
                Time = true;
                "__name__" = true;
                host = true;
                instance = true;
                job = true;
                kind = true;
              };
              renameByName = {
                Value = "Size";
                path = "Path";
              };
            };
          }
        ];
        sortBy = [
          {
            desc = true;
            displayName = "Size";
          }
        ];
        overrides = [
          {
            matcher = {
              id = "byName";
              options = "Size";
            };
            properties = [
              {
                id = "unit";
                value = "bytes";
              }
            ];
          }
        ];
      })
      (dashLib.mkBarGauge {
        title = "Media Sync & VPN Timers: Hours Since Last Run";
        expr = "(time() - max by (name) (node_systemd_timer_last_trigger_seconds{host=\"${host}\", name=~\"${mediaTimers}\"} > 0)) / 3600";
        gridPos = dashLib.mkGridPos 16 60 8 8;
        legendFormat = "{{name}}";
        unit = "h";
        max = 48;
        thresholds = dashLib.mkThresholdSteps {
          orange = 26;
          red = 48;
        };
      })
      (dashLib.mkLogs {
        title = "Log Browser (service / level / search filters above)";
        expr = "${mediaLogs} | level=~\"$level\" |~ `(?i)$search`";
        gridPos = dashLib.mkGridPos 0 68 24 16;
      })
      (dashLib.mkTimeseries {
        title = "Arr health issues";
        expr = "arr_health_issues{host=\"${host}\"}";
        legendFormat = "{{app}}";
        gridPos = dashLib.mkGridPos 0 84 8 8;
      })
      (dashLib.mkTimeseries {
        title = "Oldest sampled queue item";
        expr = "arr_queue_sample_oldest_seconds{host=\"${host}\"}";
        legendFormat = "{{app}}";
        unit = "s";
        gridPos = dashLib.mkGridPos 8 84 8 8;
      })
      (dashLib.mkTimeseries {
        title = "Configuration drift and failed checks";
        expr = "{host=\"${host}\", __name__=~\"arr_drift_changes|arr_reconcile_failures\"}";
        legendFormat = "{{__name__}}";
        gridPos = dashLib.mkGridPos 16 84 8 8;
      })
      (dashLib.mkTimeseries {
        title = "Media audit and BitMagnet";
        expr = "{host=\"${host}\", __name__=~\"arr_media_.*_bytes|arr_bitmagnet_database_bytes\"}";
        legendFormat = "{{__name__}}";
        unit = "bytes";
        gridPos = dashLib.mkGridPos 0 92 8 8;
      })
      (dashLib.mkTimeseries {
        title = "Subtitle coverage by language";
        expr = "100 * arr_subtitle_items{host=\"${host}\",kind=~\"english|portuguese\"} / ignoring(kind) group_left() (arr_subtitle_items{host=\"${host}\",kind=\"eligible\"} > 0)";
        legendFormat = "{{kind}}";
        unit = "percent";
        gridPos = dashLib.mkGridPos 8 92 8 8;
      })
      (dashLib.mkTimeseries {
        title = "Mean request to observed availability";
        expr = "arr_requests_observed_seconds_sum{host=\"${host}\"} / (arr_requests_observed{host=\"${host}\"} > 0)";
        unit = "s";
        legendFormat = "Observed requests";
        gridPos = dashLib.mkGridPos 16 92 8 8;
      })
    ];
}
