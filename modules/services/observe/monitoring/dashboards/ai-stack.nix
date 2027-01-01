{ pkgs }:
let
  inherit (pkgs) lib;
  dashLib = import ./lib.nix;
  allAddresses = import ../../../../addresses.nix;
  inherit (allAddresses.monitoring) aiUnits;

  aiHosts = lib.attrNames aiUnits;
  units = names: lib.concatMapStringsSep "|" (name: "${name}[.]service") names;

  # sd-cpp-fetch exits 0 after verifying weights and stays `inactive` normally;
  # omit it from the daemon state timeline (where 0 renders red Inactive) while
  # keeping it in Failed AI Units, AiUnitFailed, and the log unit filter.
  aiDaemonUnits = lib.mapAttrs (_: lib.subtractLists [ "sd-cpp-fetch" ]) aiUnits;

  yifuwuqiSplit = lib.partition (lib.hasPrefix "podman-") aiUnits.yifuwuqi;
  yifuwuqiContainerRegex =
    lib.concatMapStringsSep "|" (lib.removePrefix "podman-")
      yifuwuqiSplit.right;

  unitSelector =
    hostUnits: extra:
    lib.concatStringsSep " or " (
      lib.mapAttrsToList (
        host: names: "node_systemd_unit_state{host=\"${host}\", name=~\"${units names}\"${extra}}"
      ) hostUnits
    );

  # Values follow mkStateTimeline's mappings; omit `or vector(0)` so offline
  # yitaishi windows stay blank rather than painting red Inactive.
  aiUnitState = lib.concatStringsSep " + " (
    lib.mapAttrsToList
      (
        state: value:
        "${toString value} * sum by (host, name) (${unitSelector aiDaemonUnits '', state="${state}"''})"
      )
      {
        active = 1;
        failed = 2;
        activating = 3;
        deactivating = 4;
      }
  );

  # Preserve `host` and map both native cgroups and Podman container names onto
  # systemd unit names so defaultLokiLinks open matching journal streams.
  byYifuwuqiNative =
    expr:
    "sum by (host, name) (label_replace(${expr}, \"name\", \"$1\", \"id\", \"/system.slice/(.+)\"))";
  byYifuwuqiContainer =
    expr:
    "sum by (host, name) (label_replace(${expr}, \"name\", \"podman-$1.service\", \"name\", \"(.+)\"))";
  nativeCgroups = "{host=\"yifuwuqi\", id=~\"/system.slice/(${units yifuwuqiSplit.wrong})\"}";
  containerCgroups = "{host=\"yifuwuqi\", name=~\"${yifuwuqiContainerRegex}\"}";

  gpuSelector = ''{host=~"${lib.concatStringsSep "|" aiHosts}", job=~"node|node-workstation"}'';

  # textMode = "value_and_name" keeps {{model}} visible even with 1 loaded model
  # (--models-max 1); Grafana's default "auto" collapses 1-series stats to value only.
  mkLoadedModelStat = host: noValue: {
    title = "${host} Loaded Model";
    expr = ''up{host="${host}", job="llama-cpp"} == 1'';
    legendFormat = "{{model}}";
    instant = true;
    inherit noValue;
    textMode = "value_and_name";
    mappings = dashLib.mkValueMappings {
      "1" = {
        color = "green";
        text = "Loaded";
      };
    };
  };

  aiLogs = lib.concatStringsSep " " (
    [
      "{host=~\"$host\", unit=~\"$unit\"}"
      "| decolorize"
    ]
    ++ dashLib.logLevelStages
  );
in
dashLib.mkDashboard {
  uid = "ai-stack";
  title = "AI Stack";
  refresh = "30s";
  templating = [
    (dashLib.mkCustomVariable "host" "Host" aiHosts)
    (dashLib.mkCustomVariable "unit" "AI service" (
      map (name: "${name}.service") (lib.unique (lib.concatLists (lib.attrValues aiUnits)))
    ))
    (dashLib.mkCustomVariable "level" "Log level" (dashLib.logLevelNames ++ [ "other" ]))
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
        title = "yitaishi Status";
        expr = ''up{host="yitaishi", job="node-workstation"} or vector(0)'';
        legendFormat = "yitaishi";
        instant = true;
        mappings = dashLib.mkValueMappings {
          "0" = {
            color = "blue";
            text = "Offline";
          };
          "1" = {
            color = "green";
            text = "Online";
          };
        };
      }
      (mkLoadedModelStat "yifuwuqi" "Idle")
      (mkLoadedModelStat "yitaishi" "Idle / Offline")
      {
        title = "Failed AI Units";
        expr = "count((${unitSelector aiUnits '', state="failed"''}) == 1) or vector(0)";
        legendFormat = "Failed";
        instant = true;
        thresholds = dashLib.alertThresholds;
      }
      {
        title = "Queued Requests (Loaded Model)";
        expr = ''sum(llamacpp:requests_deferred{job="llama-cpp"}) or vector(0)'';
        legendFormat = "Queued";
        instant = true;
        thresholds = dashLib.mkThresholdSteps {
          orange = 1;
          red = 4;
        };
      }
      {
        title = "VRAM Used";
        expr = "node_drm_memory_vram_used_bytes${gpuSelector}";
        legendFormat = "{{host}} {{card}}";
        unit = "bytes";
        instant = true;
        noValue = "Offline";
        textMode = "value_and_name";
      }
    ]
    ++ [
      (dashLib.mkTimeseries {
        title = "Prompt Throughput (tokens/s)";
        expr = ''rate(llamacpp:prompt_tokens_total{job="llama-cpp"}[2m]) / (rate(llamacpp:prompt_seconds_total{job="llama-cpp"}[2m]) > 0)'';
        gridPos = dashLib.mkGridPos 0 4 8 8;
        legendFormat = "{{host}} {{model}}";
      })
      (dashLib.mkTimeseries {
        title = "Generation Throughput (tokens/s)";
        expr = ''rate(llamacpp:tokens_predicted_total{job="llama-cpp"}[2m]) / (rate(llamacpp:tokens_predicted_seconds_total{job="llama-cpp"}[2m]) > 0)'';
        gridPos = dashLib.mkGridPos 8 4 8 8;
        legendFormat = "{{host}} {{model}}";
      })
      (dashLib.mkTimeseries {
        title = "Active & Queued Requests (loaded model; excludes model-swap waits)";
        expr = ''{job="llama-cpp", __name__=~"llamacpp:requests_(processing|deferred)"}'';
        gridPos = dashLib.mkGridPos 16 4 8 8;
        legendFormat = "{{host}} {{model}} {{__name__}}";
      })
      (dashLib.mkTimeseries {
        title = "Context Peak (max observed tokens)";
        expr = ''llamacpp:n_tokens_max{job="llama-cpp"}'';
        gridPos = dashLib.mkGridPos 0 12 12 8;
        legendFormat = "{{host}} {{model}}";
      })
      (dashLib.mkTimeseries {
        title = "Speculative Draft Acceptance";
        expr = ''100 * rate(llamacpp:spec_decode_num_accepted_tokens_total{job="llama-cpp"}[5m]) / (rate(llamacpp:spec_decode_num_draft_tokens_total{job="llama-cpp"}[5m]) > 0)'';
        gridPos = dashLib.mkGridPos 12 12 12 8;
        legendFormat = "{{host}} {{model}}";
        unit = "percent";
      })
      (dashLib.mkTimeseries {
        title = "GPU Load";
        expr = "node_drm_gpu_busy_percent${gpuSelector}";
        gridPos = dashLib.mkGridPos 0 20 8 8;
        legendFormat = "{{host}} {{card}}";
        unit = "percent";
      })
      (dashLib.mkTimeseries {
        title = "GPU VRAM Used";
        expr = "node_drm_memory_vram_used_bytes${gpuSelector}";
        gridPos = dashLib.mkGridPos 8 20 8 8;
        legendFormat = "{{host}} {{card}}";
        unit = "bytes";
      })
      (dashLib.mkTimeseries {
        title = "GPU GTT Used";
        expr = "node_drm_memory_gtt_used_bytes${gpuSelector}";
        gridPos = dashLib.mkGridPos 16 20 8 8;
        legendFormat = "{{host}} {{card}}";
        unit = "bytes";
      })
      (dashLib.mkStateTimeline {
        title = "AI Service State";
        expr = aiUnitState;
        gridPos = dashLib.mkGridPos 0 28 24 12;
        legendFormat = "{{host}} {{name}}";
        links = dashLib.defaultLokiLinks;
      })
      (dashLib.mkTimeseries {
        title = "AI Services CPU (yifuwuqi)";
        expr = "${byYifuwuqiNative "rate(container_cpu_usage_seconds_total${nativeCgroups}[5m])"} or ${byYifuwuqiContainer "rate(container_cpu_usage_seconds_total${containerCgroups}[5m])"}";
        gridPos = dashLib.mkGridPos 0 40 8 8;
        legendFormat = "{{name}}";
        unit = "cores";
        links = dashLib.defaultLokiLinks;
      })
      (dashLib.mkTimeseries {
        title = "AI Services Memory (yifuwuqi)";
        expr = "${byYifuwuqiNative "container_memory_working_set_bytes${nativeCgroups}"} or ${byYifuwuqiContainer "container_memory_working_set_bytes${containerCgroups}"}";
        gridPos = dashLib.mkGridPos 8 40 8 8;
        legendFormat = "{{name}}";
        unit = "bytes";
        links = dashLib.defaultLokiLinks;
      })
      (dashLib.mkTimeseries {
        title = "AI Unit Restarts (24h, yifuwuqi)";
        expr = "sum by (host, name) (increase(systemd_service_restart_total{host=\"yifuwuqi\", name=~\"${units aiUnits.yifuwuqi}\"}[24h])) > 0";
        gridPos = dashLib.mkGridPos 16 40 8 8;
        legendFormat = "{{name}}";
        links = dashLib.defaultLokiLinks;
      })
      (dashLib.onLoki "range" (
        dashLib.mkTimeseries {
          title = "Error Lines by Service";
          expr = "sum by (host, unit) (count_over_time(${aiLogs} | level=\"error\" [$__auto]))";
          gridPos = dashLib.mkGridPos 0 48 24 8;
          legendFormat = "{{host}} {{unit}}";
          unit = "short";
          links = [
            (dashLib.mkLokiDataLink {
              host = "\${__field.labels.host}";
              unit = "\${__field.labels.unit}";
            })
          ];
        }
      ))
      (dashLib.mkLogs {
        title = "Recent Errors";
        expr = "${aiLogs} | level=\"error\"";
        gridPos = dashLib.mkGridPos 0 56 24 10;
        maxLines = 200;
      })
      (dashLib.mkLogs {
        title = "Log Browser (host / service / level / search filters above)";
        expr = "${aiLogs} | level=~\"$level\" |~ `(?i)$search`";
        gridPos = dashLib.mkGridPos 0 66 24 16;
      })
    ];
}
