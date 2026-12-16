_:
let
  dashLib = import ./lib.nix;
  hostMatch = "host=~\"$host\"";
  fsFilter = "${hostMatch},fstype!~\"tmpfs|rootfs\",mountpoint=~\"/|/persist|/boot\"";
in
dashLib.mkDashboard {
  uid = "disk";
  title = "Disk Usage";
  templating = [ (dashLib.mkHostVariable "label_values(node_filesystem_size_bytes, host)") ];
  panels = [
    (dashLib.mkStat {
      title = "Filesystem Used";
      expr = "(1 - node_filesystem_avail_bytes{${fsFilter}} / node_filesystem_size_bytes{${fsFilter}}) * 100";
      gridPos = dashLib.mkGridPos 0 0 12 4;
      legendFormat = "{{host}} {{mountpoint}}";
      unit = "percent";
      thresholds = dashLib.mkThresholdSteps {
        orange = 80;
        red = 90;
      };
    })
    (dashLib.mkStat {
      title = "Scan Age";
      expr = "(time() - node_disk_scan_timestamp_seconds{${hostMatch}}) / 3600";
      gridPos = dashLib.mkGridPos 12 0 12 4;
      legendFormat = "{{host}}";
      unit = "h";
      thresholds = dashLib.mkThresholdSteps {
        orange = 30;
        red = 50;
      };
    })
    (dashLib.mkTable {
      title = "Directory Sizes";
      expr = "node_disk_path_bytes{${hostMatch}}";
      gridPos = dashLib.mkGridPos 0 4 24 16;
      transformations = [
        {
          id = "organize";
          options = {
            excludeByName = {
              Time = true;
              "__name__" = true;
              job = true;
              instance = true;
            };
            indexByName = {
              host = 0;
              kind = 1;
              path = 2;
              Value = 3;
            };
            renameByName = {
              host = "Host";
              kind = "Kind";
              path = "Path";
              Value = "Size";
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
        {
          matcher = {
            id = "byName";
            options = "Kind";
          };
          properties = [
            {
              id = "custom.cellOptions";
              value = {
                type = "color-text";
              };
            }
            {
              id = "mappings";
              value = dashLib.mkValueMappings {
                "data" = {
                  color = "green";
                  text = "data";
                };
                "system" = {
                  color = "orange";
                  text = "system";
                };
              };
            }
          ];
        }
      ];
    })
  ];
}
