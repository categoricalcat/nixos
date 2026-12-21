_:
let
  dashLib = import ./lib.nix;

  top10 = labels: expression: "topk(10, sum by(${labels}) (${expression}))";

  hostMatch = "host=~\"$host\"";

  summaryPanels = [
    {
      title = "Workload Targets Down";
      expr = "count(up{${hostMatch},job=~\"process|systemd\"} == 0) or vector(0)";
      legendFormat = "Down";
      thresholds = dashLib.alertThresholds;
    }
    {
      title = "Tracked Programs";
      expr = "count(namedprocess_namegroup_num_procs{${hostMatch}} > 0) or vector(0)";
      legendFormat = "Groups";
    }
  ];

  programPanels = [
    {
      title = "Top Programs: CPU";
      expr = top10 "host, groupname" "rate(namedprocess_namegroup_cpu_seconds_total{${hostMatch}}[5m])";
      unit = "cores";
    }
    {
      title = "Top Programs: Resident Memory";
      expr = top10 "host, groupname" "namedprocess_namegroup_memory_bytes{${hostMatch},memtype=\"resident\"}";
      unit = "bytes";
    }
    {
      title = "Top Programs: Disk I/O";
      expr = top10 "host, groupname" "rate(namedprocess_namegroup_read_bytes_total{${hostMatch}}[5m]) + rate(namedprocess_namegroup_write_bytes_total{${hostMatch}}[5m])";
      unit = "Bps";
    }
  ];
in
dashLib.mkDashboard {
  uid = "workloads";
  title = "Workloads";
  templating = [ (dashLib.mkHostVariable "label_values(up{job=~\"process|systemd\"}, host)") ];
  panels =
    dashLib.mkStatRow summaryPanels
    ++ dashLib.mkTopRow {
      y = 4;
      groupLabel = "groupname";
      items = programPanels;
    }
    ++ [
      (dashLib.mkTimeseries {
        title = "Top Systemd Units: Network";
        expr = top10 "host, name" "rate(systemd_service_ip_ingress_bytes{${hostMatch}}[5m]) + rate(systemd_service_ip_egress_bytes{${hostMatch}}[5m])";
        gridPos = dashLib.mkGridPos 0 12 12 8;
        legendFormat = "{{host}} {{name}}";
        unit = "Bps";
        links = dashLib.defaultLokiLinks;
      })
      (dashLib.mkTimeseries {
        title = "Systemd Unit Restarts (1h)";
        expr = "${top10 "host, name" "increase(systemd_service_restart_total{${hostMatch}}[1h])"} > 0";
        gridPos = dashLib.mkGridPos 12 12 12 8;
        legendFormat = "{{host}} {{name}}";
        links = dashLib.defaultLokiLinks;
      })
    ];
}
