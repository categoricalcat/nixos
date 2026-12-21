_:
let
  dashLib = import ./lib.nix;

  top10 = labels: expression: "topk(10, sum by(${labels}) (${expression}))";

  hostMatch = "host=~\"$host\"";

  summaryPanels = [
    {
      title = "cAdvisor Targets Down";
      expr = "count(up{${hostMatch},job=\"cadvisor\"} == 0) or vector(0)";
      legendFormat = "Down";
      thresholds = dashLib.alertThresholds;
    }
    {
      title = "Podman Restarts (15m)";
      expr = "sum(increase(systemd_service_restart_total{${hostMatch},name=~\"podman-.+[.]service\"}[15m])) or vector(0)";
      legendFormat = "Restarts";
      thresholds = dashLib.alertThresholds;
    }
    {
      title = "Running Containers";
      expr = "count(container_last_seen{${hostMatch},name!=\"\"}) or vector(0)";
      legendFormat = "Containers";
    }
  ];

  containerPanels = [
    {
      title = "Top Containers: CPU";
      expr = top10 "host, name" "rate(container_cpu_usage_seconds_total{${hostMatch},name!=\"\"}[5m])";
      unit = "cores";
    }
    {
      title = "Top Containers: Memory";
      expr = top10 "host, name" "container_memory_working_set_bytes{${hostMatch},name!=\"\"}";
      unit = "bytes";
    }
    {
      title = "Top Containers: Network";
      expr = top10 "host, name" "rate(container_network_receive_bytes_total{${hostMatch},name!=\"\"}[5m]) + rate(container_network_transmit_bytes_total{${hostMatch},name!=\"\"}[5m])";
      unit = "Bps";
    }
  ];
in
dashLib.mkDashboard {
  uid = "containers";
  title = "Containers";
  templating = [ (dashLib.mkHostVariable "label_values(up{job=\"cadvisor\"}, host)") ];
  panels =
    dashLib.mkStatRow summaryPanels
    ++ dashLib.mkTopRow {
      y = 4;
      groupLabel = "name";
      items = containerPanels;
    }
    ++ [
      (dashLib.mkTimeseries {
        title = "Top Containers: Block I/O";
        expr = top10 "host, name" "rate(container_fs_reads_bytes_total{${hostMatch},name!=\"\"}[5m]) + rate(container_fs_writes_bytes_total{${hostMatch},name!=\"\"}[5m])";
        gridPos = dashLib.mkGridPos 0 12 24 8;
        legendFormat = "{{host}} {{name}}";
        unit = "Bps";
      })
    ];
}
