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
  centralHost = monitoringLib.getCentralHost allAddresses;
  loki = centralHost.services.loki;
  dataDir = monitoring.dataDirs.loki;
  retention = "168h";
in
{
  config = lib.mkMerge [
    {
      assertions = [
        (monitoringLib.mkCentralHostAssertion {
          modulePath = "modules/services/observe/monitoring/loki.nix";
          inherit monitoring;
          hostName = config.networking.hostName;
        })
      ];
    }
    (lib.mkIf config.services.loki.enable {
      services = {
        loki = {
          inherit dataDir;

          configuration = {
            auth_enabled = false;

            analytics.reporting_enabled = false;

            server = {
              http_listen_address = "127.0.0.1";
              http_listen_port = loki.port;
              grpc_listen_address = "127.0.0.1";
              grpc_listen_port = 9096;
            };

            common = {
              path_prefix = dataDir;
              replication_factor = 1;
              ring = {
                # Ring and RPC stay on loopback; the LAN only sees the mTLS ingress.
                instance_addr = "127.0.0.1";
                kvstore.store = "inmemory";
              };
            };

            # Single-binary: dial the query-frontend directly. The frontend ring
            # autodetects the LAN address, but gRPC binds loopback only.
            frontend_worker.frontend_address = "127.0.0.1:9096";

            schema_config.configs = [
              {
                from = "2024-01-01";
                store = "tsdb";
                object_store = "filesystem";
                schema = "v13";
                index = {
                  prefix = "index_";
                  period = "24h";
                };
              }
            ];

            storage_config.filesystem.directory = "${dataDir}/chunks";

            compactor = {
              working_directory = "${dataDir}/compactor";
              compaction_interval = "10m";
              retention_enabled = true;
              retention_delete_delay = "2h";
              delete_request_store = "filesystem";
            };

            limits_config = {
              retention_period = retention;
              allow_structured_metadata = true;
            };
          };
        };

        nginx.virtualHosts."_loki-push" = {
          listen = [
            {
              addr = "127.0.0.1";
              port = loki.pushPort;
              ssl = false;
            }
          ];
          extraConfig = ''
            allow 127.0.0.1;
            deny all;
            client_max_body_size 10m;
          '';
          locations = {
            "= /loki/api/v1/push" = {
              proxyPass = "http://127.0.0.1:${toString loki.port}/loki/api/v1/push";
              extraConfig = ''
                if ($request_method != POST) {
                  return 404;
                }
              '';
            };
            "/".return = 404;
          };
        };
      };

      systemd = {
        # Push-only tailnet path for yitaishi: a FreeBind socket forwards to a
        # loopback nginx listener that accepts only POST /loki/api/v1/push so
        # nginx never binds the tailnet address and yitaishi cannot query or delete logs.
        sockets.loki-tailnet-proxy = {
          description = "Tailnet push-only socket for Loki";
          wantedBy = [ "sockets.target" ];
          socketConfig = {
            ListenStream = "${centralHost.network.tailscale.ipv4.host}:${toString loki.tailnetPort}";
            FreeBind = true;
          };
        };

        services = {
          loki = {
            confinement.enable = true;
            serviceConfig = removeAttrs systemdHardening [ "ProcSubset" ] // {
              # The nixpkgs module sets ProtectSystem=full; strict wins here.
              ProtectSystem = lib.mkForce "strict";
              # Go's net.Interfaces (ring/memberlist address autodetect) needs netlink.
              RestrictAddressFamilies = lib.splitString " " "AF_UNIX AF_INET AF_INET6 AF_NETLINK";
              # Data lives outside the state directory, on the persistent volume.
              BindPaths = [ dataDir ];
              BindReadOnlyPaths = [
                "/etc/passwd"
                "/etc/group"
                "/etc/nsswitch.conf"
                "-/etc/resolv.conf"
                "-/etc/localtime"
              ];
              # Loopback only: the ingress reaches Loki in the same netns, and the
              # central host scrapes it through the same vhost.
              IPAddressAllow = [ "localhost" ];
            };
          };

          loki-tailnet-proxy = {
            description = "Forward tailnet Loki push connections to loopback nginx";
            requires = [
              "loki-tailnet-proxy.socket"
              "nginx.service"
            ];
            after = [
              "loki-tailnet-proxy.socket"
              "nginx.service"
            ];
            confinement.enable = true;
            serviceConfig = systemdHardening // {
              DynamicUser = true;
              ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd --exit-idle-time=5m 127.0.0.1:${toString loki.pushPort}";
              IPAddressDeny = "any";
              IPAddressAllow = [
                "localhost"
                "${allAddresses.hosts.yitaishi.network.tailscale.ipv4.host}/32"
              ];
            };
          };
        };
      };
    })
  ];
}
