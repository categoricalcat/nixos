{
  allAddresses,
  config,
  lib,
  pkgs,
  systemdHardening,
  ...
}:

let
  monitoringLib = import ./lib.nix;
  hostName = config.networking.hostName;
  centralHost = monitoringLib.getCentralHost allAddresses;
  mtls = config.yi.mtls;

  # Loki binds loopback, so the ingress is its only reachable front door even
  # with mTLS off; only the scheme changes then.
  scheme = if mtls.enable then "https" else "http";
  endpoint = "${scheme}://${monitoringLib.ingressAddress centralHost}/loki";
in
{
  imports = [ ../../ingress/mtls ];

  config = lib.mkIf config.services.vector.enable {
    services.vector = {
      journaldAccess = true;
      # Cap shutdown flush retries when Loki is unreachable (nixpkgs defaults to 60s).
      gracefulShutdownLimitSecs = 5;

      settings = {
        sources.journald.type = "journald";

        transforms.enrich_journal = {
          type = "remap";
          inputs = [ "journald" ];
          source = ''
            unit = string(._SYSTEMD_UNIT) ?? ""
            if unit == "" {
              unit = string(.SYSLOG_IDENTIFIER) ?? ""
            }
            if unit == "" {
              unit = "system"
            }
            .unit = unit
            # Loki answers any local account, so a logged launch token would cross accounts.
            .message = replace(string(.message) ?? "", r'token=[^\s&"]+', "token=<redacted>")
          '';
        };

        sinks.loki = {
          type = "loki";
          inputs = [ "enrich_journal" ];
          inherit endpoint;
          labels = {
            host = hostName;
            job = "systemd-journal";
            unit = "{{ unit }}";
          };
          encoding.codec = "text";
        }
        // lib.optionalAttrs mtls.enable {
          tls = {
            ca_file = mtls.caFile;
            crt_file = mtls.clientCert;
            key_file = mtls.clientKey;
          };
        };
      };
    };

    systemd.services.vector = {
      # Reverse-order shutdown on centralHost so vector flushes before local nginx/loki stop.
      after = lib.optionals (hostName == allAddresses.monitoring.centralHost) [
        "loki.service"
        "nginx.service"
      ];
      confinement.enable = true;
      # The journald source spawns `journalctl` from PATH; the chroot only
      # carries Exec* closures, so systemd's binary and PATH entry come along.
      confinement.packages = [ pkgs.systemd ];
      path = [ pkgs.systemd ];
      serviceConfig = removeAttrs systemdHardening [ "ProcSubset" ] // {
        # Vector here only reads the journal and pushes to Loki; the nixpkgs
        # default grant is for configs that bind privileged ports.
        AmbientCapabilities = lib.mkForce "";
        # identity keeps SupplementaryGroups (systemd-journal, mtls) mapped;
        # the default "self" namespace would remap both to nobody.
        PrivateUsers = lib.mkForce "identity";
        BindReadOnlyPaths = [
          "/etc/passwd"
          "/etc/group"
          "/etc/nsswitch.conf"
          # journalctl identifies the boot via machine-id and reads the
          # journal files the systemd-journal group already grants.
          "/etc/machine-id"
          "-/var/log/journal"
          "-/run/log/journal"
        ]
        ++ lib.optionals mtls.enable [ "/persist/keys/mtls" ];
      };
    };
  };
}
