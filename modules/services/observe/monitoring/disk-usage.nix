{
  allAddresses,
  config,
  lib,
  ...
}:

let
  cfg = config.services.disk-usage;
  inherit (allAddresses.monitoring) nodeTextfileDir;
in
{
  options.services.disk-usage = {
    enable = lib.mkEnableOption "Directory disk usage textfile exporter";

    paths = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.enum [
          "data"
          "system"
        ]
      );
      default = { };
      example = {
        "/srv/shares/share" = "data";
        "/nix" = "system";
      };
      description = "Directories measured daily with `du -sx` as `node_disk_path_bytes`, keyed by absolute path: `data` paths are cleaned by hand, `system` paths by the maintenance timers.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.all (path: builtins.match "/[^\"\\\n]*" path != null) (lib.attrNames cfg.paths);
        message = "services.disk-usage.paths: keys must be absolute paths without double quotes, backslashes or newlines (they become Prometheus label values)";
      }
    ];

    systemd = {
      tmpfiles.rules = [ "d ${nodeTextfileDir} 0755 root root - -" ];

      services.disk-usage = {
        description = "Directory disk usage textfile exporter";
        enableStrictShellChecks = true;
        scriptArgs = nodeTextfileDir;
        script = ''
          textfile_dir=$1
          tmp_file="$textfile_dir/disk-usage.prom.$$"
          trap 'rm -f "$tmp_file"' EXIT
          success=1

          scan_path() {
            local output
            if [ ! -d "$1" ]; then success=0; return 0; fi
            # du exits 1 when entries vanish or are unreadable mid-walk but still prints the total.
            if ! output=$(du -sx --block-size=1 -- "$1"); then success=0; return 0; fi
            if [ -n "$output" ]; then
              printf 'node_disk_path_bytes{path="%s",kind="%s"} %s\n' "$1" "$2" "''${output%%$'\t'*}"
            else
              success=0
            fi
          }

          {
            echo '# HELP node_disk_path_bytes Disk usage in bytes of a configured directory (single filesystem, not summed)'
            echo '# TYPE node_disk_path_bytes gauge'
            ${lib.concatMapAttrsStringSep "\n" (
              path: kind: "scan_path ${lib.escapeShellArg path} ${kind}"
            ) cfg.paths}
            echo '# HELP node_disk_scan_success Whether every configured directory produced a complete size in the last scan'
            echo '# TYPE node_disk_scan_success gauge'
            echo "node_disk_scan_success $success"
            echo '# HELP node_disk_scan_timestamp_seconds Unix timestamp of the last directory disk usage scan'
            echo '# TYPE node_disk_scan_timestamp_seconds gauge'
            echo "node_disk_scan_timestamp_seconds $(date +%s)"
          } >"$tmp_file"

          chmod 0644 "$tmp_file"
          mv "$tmp_file" "$textfile_dir/disk-usage.prom"
        '';
        serviceConfig = {
          Type = "oneshot";
          Nice = 19;
          IOSchedulingClass = "idle";
          CPUSchedulingPolicy = "idle";
          PrivateTmp = true;
          PrivateNetwork = true;
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ProtectHome = "read-only";
          ReadWritePaths = [ nodeTextfileDir ];
          TimeoutStartSec = "30m";
        };
      };

      timers.disk-usage = config.yi.maintenance.slots.diskUsage.timer // {
        description = "Daily directory disk usage scan";
      };
    };
  };
}
