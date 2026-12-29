{
  allAddresses,
  config,
  lib,
  systemdHardening,
  ...
}:

let
  inherit (allAddresses) monitoring;
  monitoringLib = import ./lib.nix;
  hostName = config.networking.hostName;
in
{
  config = lib.mkMerge [
    {
      assertions = [
        (monitoringLib.mkCentralHostAssertion {
          modulePath = "modules/services/observe/monitoring/workload-metrics.nix";
          inherit monitoring hostName;
        })
      ];
    }
    (lib.mkIf config.services.cadvisor.enable {
      services = {
        cadvisor = {
          listenAddress = "127.0.0.1";
          extraOptions = [
            # `dockerSocket.enable` aliases docker.sock to Podman, and cAdvisor's
            # Docker handler would claim the libpod scopes and fail.
            "--docker=unix:///dev/null"
            "--housekeeping_interval=15s"
            "--podman=unix:///run/podman/podman.sock"
          ];
        };

        prometheus = {
          ruleFiles = [ ./rules/workloads.yml ];
          scrapeConfigs = [
            {
              job_name = "cadvisor";
              static_configs = [
                {
                  targets = [ "127.0.0.1:${toString config.services.cadvisor.port}" ];
                  labels.host = hostName;
                }
              ];
              relabel_configs = monitoringLib.hostRelabelConfig;
              # cAdvisor also exports crun's inner `container` cgroup under the
              # scope id plus a trailing `/`; drop it so each container counts once.
              metric_relabel_configs = [
                {
                  source_labels = [ "id" ];
                  regex = ".+/";
                  action = "drop";
                }
              ];
            }
          ];
        };
      };

      systemd.services.cadvisor = monitoringLib.mkWantsAfter [ "podman.socket" ] // {
        # Drop nixpkgs' blocking `until curl /containers/` postStart loop:
        # nothing orders after cadvisor (Prometheus scrapes asynchronously),
        # and the loop held up multi-user.target for ~15s on cold boot.
        postStart = lib.mkForce "";
        serviceConfig =
          # cAdvisor must see every PID (ProtectProc off) and may enter container
          # namespaces (RestrictNamespaces off); capabilities stay unset for
          # reading delegated cgroup subtrees. /home stays visible read-only so
          # filesystem accounting keeps covering it; netlink feeds network stats.
          removeAttrs systemdHardening [
            "ProtectProc"
            "ProcSubset"
            "RestrictNamespaces"
            "CapabilityBoundingSet"
          ]
          // {
            ProtectHome = "read-only";
            RestrictAddressFamilies = [
              "AF_UNIX"
              "AF_INET"
              "AF_INET6"
              "AF_NETLINK"
            ];
          };
      };
    })
  ];
}
