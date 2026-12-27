{ pkgs }:
let
  inherit (pkgs) lib;
  dashLib = import ./lib.nix;

  units = suffix: names: lib.concatMapStringsSep "|" (name: "${name}[.]${suffix}") names;

  nativeDaemons = lib.splitString " " "jellyfin radarr sonarr lidarr readarr bazarr prowlarr seerr digarr";
  nativeOneshots = lib.splitString " " "jellyfin-reconcile arr-reconcile digarr-reconcile bitmagnet-prune recyclarr soularr";
  containerNames = lib.splitString " " "gluetun qbittorrent slskd flaresolverr torrent-indexer bitmagnet bitmagnet-db pinepods pinepods-db pinepods-valkey";
  nativeDaemonUnits = units "service" nativeDaemons;
  nativeUnits = units "service" (nativeDaemons ++ nativeOneshots);
  containerUnits = units "service" (map (name: "podman-${name}") containerNames);
  allUnits = "${nativeUnits}|${containerUnits}";
  mediaContainers = lib.concatStringsSep "|" containerNames;
  nativeProcs = "jellyfin|Radarr|Sonarr|Lidarr|Readarr|Prowlarr|ffmpeg";
  mediaTimers = units "timer" [
    "recyclarr"
    "soularr"
    "bitmagnet-prune"
    "restart-gluetun"
  ];
  host = "yifuwuqi";
in
dashLib.mkDashboard {
  uid = "arr-media";
  title = "Arr & Media Stack";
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
        expr = "sum(node_disk_path_bytes{host=\"${host}\", path=~\"/persist/media/.*\"})";
        legendFormat = "Media";
        unit = "bytes";
      }
    ]
    ++ [
      (dashLib.mkTimeseries {
        title = "Jellyfin HTTP Request Rate (by status)";
        expr = "sum by (code) (rate(http_requests_received_total{host=\"${host}\", job=\"jellyfin\"}[5m]))";
        gridPos = dashLib.mkGridPos 0 4 8 8;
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
        gridPos = dashLib.mkGridPos 8 4 8 8;
        legendFormat = "p95";
        unit = "s";
      })
      (dashLib.mkTimeseries {
        title = "Jellyfin In-Flight Requests";
        expr = "sum(http_requests_in_progress{host=\"${host}\", job=\"jellyfin\"})";
        gridPos = dashLib.mkGridPos 16 4 8 8;
        legendFormat = "In-flight";
      })
      (dashLib.mkTimeseries {
        title = "Media & Arr Unit Restarts (24h)";
        expr = "sum by (name) (increase(systemd_service_restart_total{host=\"${host}\", name=~\"${allUnits}\"}[24h])) > 0";
        gridPos = dashLib.mkGridPos 0 12 12 8;
        legendFormat = "{{name}}";
        links = dashLib.defaultLokiLinks;
      })
      (dashLib.mkTimeseries {
        title = "Native Units Network I/O";
        expr = "sum by (name) (rate(systemd_service_ip_ingress_bytes{host=\"${host}\", name=~\"${nativeDaemonUnits}\"}[5m]) + rate(systemd_service_ip_egress_bytes{host=\"${host}\", name=~\"${nativeDaemonUnits}\"}[5m]))";
        gridPos = dashLib.mkGridPos 12 12 12 8;
        legendFormat = "{{name}}";
        unit = "Bps";
        links = dashLib.defaultLokiLinks;
      })
      (dashLib.mkTimeseries {
        title = "Media Containers: CPU";
        expr = "sum by (name) (rate(container_cpu_usage_seconds_total{host=\"${host}\", name=~\"${mediaContainers}\"}[5m]))";
        gridPos = dashLib.mkGridPos 0 20 8 8;
        legendFormat = "{{name}}";
        unit = "cores";
      })
      (dashLib.mkTimeseries {
        title = "Media Containers: Memory";
        expr = "sum by (name) (container_memory_working_set_bytes{host=\"${host}\", name=~\"${mediaContainers}\"})";
        gridPos = dashLib.mkGridPos 8 20 8 8;
        legendFormat = "{{name}}";
        unit = "bytes";
      })
      (dashLib.mkTimeseries {
        title = "Media Containers: Network (VPN & Downloads)";
        expr = "sum by (name) (rate(container_network_receive_bytes_total{host=\"${host}\", name=~\"${mediaContainers}\"}[5m]) + rate(container_network_transmit_bytes_total{host=\"${host}\", name=~\"${mediaContainers}\"}[5m]))";
        gridPos = dashLib.mkGridPos 16 20 8 8;
        legendFormat = "{{name}}";
        unit = "Bps";
      })
      (dashLib.mkTimeseries {
        title = "Native Media & Arr Processes: Resident Memory";
        expr = "sum by (groupname) (namedprocess_namegroup_memory_bytes{host=\"${host}\", memtype=\"resident\", groupname=~\"${nativeProcs}\"})";
        gridPos = dashLib.mkGridPos 0 28 8 8;
        legendFormat = "{{groupname}}";
        unit = "bytes";
      })
      (dashLib.mkTable {
        title = "Media Storage Breakdown";
        expr = "node_disk_path_bytes{host=\"${host}\", path=~\"/persist/media/.*\"}";
        gridPos = dashLib.mkGridPos 8 28 8 8;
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
        gridPos = dashLib.mkGridPos 16 28 8 8;
        legendFormat = "{{name}}";
        unit = "h";
        max = 48;
        thresholds = dashLib.mkThresholdSteps {
          orange = 26;
          red = 48;
        };
      })
    ];
}
