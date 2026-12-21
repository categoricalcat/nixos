{ pkgs }:
let
  inherit (pkgs) lib;
  dashLib = import ./lib.nix;

  units =
    suffix: names: lib.concatMapStringsSep "|" (name: "${name}.${suffix}") (lib.splitString " " names);
  dailyTimers = units "timer" "podman-auto-update recyclarr hydra-update-gc-roots postgresqlBackup-hydra";
  weeklyTimers = units "timer" "nh-clean podman-prune fstrim";
  maintenanceServices = units "service" "nh-clean podman-prune podman-auto-update fstrim recyclarr hydra-update-gc-roots hydra-cache-sync postgresqlBackup-hydra security-audit-cve restart-gluetun";
  timerAge =
    timers: scale:
    "(time() - max by (host, name) (node_systemd_timer_last_trigger_seconds{name=~\"${timers}\"})) / ${toString scale}";
in
dashLib.mkDashboard {
  uid = "systemd-units";
  title = "Systemd Units";
  panels = [
    (dashLib.mkStat {
      title = "Failed Units";
      expr = "count(node_systemd_unit_state{state=\"failed\"})";
      gridPos = dashLib.mkGridPos 0 0 12 4;
      legendFormat = "Failed units";
    })
    (dashLib.mkStat {
      title = "Active Units";
      expr = "count(node_systemd_unit_state{state=\"active\"})";
      gridPos = dashLib.mkGridPos 12 0 12 4;
      legendFormat = "Active units";
    })
    (dashLib.mkTimeseries {
      title = "Unit State Changes / Restarts";
      expr = "sum by(host, name) (changes(node_systemd_unit_state{state=\"active\"}[1h])) > 0";
      gridPos = dashLib.mkGridPos 0 4 24 10;
      legendFormat = "{{host}} {{name}}";
      links = dashLib.defaultLokiLinks;
    })
    (dashLib.mkStat {
      title = "Failed Maintenance Units";
      expr = "count(node_systemd_unit_state{state=\"failed\", name=~\"${maintenanceServices}\"} == 1) or vector(0)";
      gridPos = dashLib.mkGridPos 0 14 6 6;
      legendFormat = "Failed maintenance units";
      thresholds = dashLib.alertThresholds;
    })
    (dashLib.mkBarGauge {
      title = "Daily Maintenance: Last Run";
      expr = timerAge dailyTimers 3600;
      gridPos = dashLib.mkGridPos 6 14 9 6;
      legendFormat = "{{host}} {{name}}";
      unit = "h";
      max = 50;
      thresholds = dashLib.mkThresholdSteps {
        orange = 26;
        red = 50;
      };
    })
    (dashLib.mkBarGauge {
      title = "Weekly Maintenance: Last Run";
      expr = timerAge weeklyTimers 86400;
      gridPos = dashLib.mkGridPos 15 14 9 6;
      legendFormat = "{{host}} {{name}}";
      unit = "d";
      max = 15;
      thresholds = dashLib.mkThresholdSteps {
        orange = 8;
        red = 15;
      };
    })
  ];
}
