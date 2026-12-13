{
  allAddresses,
  config,
  lib,
  pkgs,
  utils,
  ...
}:

let
  shares = [
    "share"
    "the.files"
  ];

  mountPoints = map (name: "/mnt/nfs/${name}") shares;
  automountUnitNames = map (
    mountPoint: "${utils.escapeSystemdPath mountPoint}.automount"
  ) mountPoints;
  mountUnitNames = map (mountPoint: "${utils.escapeSystemdPath mountPoint}.mount") mountPoints;

  serverIp = allAddresses.hosts.yifuwuqi.network.tailscale.ipv4.host;
  mountCommonOptions = [
    "vers=4.2"
    "proto=tcp"
    "hard"
    "timeo=100"
    "retrans=3"
    "noatime"
    "nodiratime"
    "x-systemd.automount"
    "x-systemd.mount-timeout=10s"
    "noauto"
    "nofail"
    "_netdev"
  ]
  ++ lib.optional config.services.tailscale.enable "x-systemd.after=tailscaled.service";

  recoverScript = pkgs.writeShellApplication {
    name = "nfs-mounts-recover";
    runtimeInputs = [ config.systemd.package ];
    text = ''
      for unit in ${lib.escapeShellArgs automountUnitNames}; do
        if systemctl is-failed "$unit" >/dev/null 2>&1; then
          mount_unit="''${unit%.automount}.mount"
          systemctl reset-failed "$unit" "$mount_unit"
          systemctl restart "$unit"
        fi
      done
    '';
  };
in
{
  boot.supportedFilesystems = [ "nfs" ];

  fileSystems = lib.genAttrs mountPoints (mountPoint: {
    device = "${serverIp}:/${baseNameOf mountPoint}";
    fsType = "nfs";
    options = mountCommonOptions;
  });

  systemd = {
    services."user@" = {
      after = mountUnitNames ++ automountUnitNames;
    };

    services.nfs-mounts-recover = {
      description = "Recover failed NFS automount units";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe recoverScript;
      };
    };

    timers.nfs-mounts-recover = {
      description = "Periodically recover failed NFS automount units";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1min";
        OnUnitActiveSec = "30s";
      };
    };
  };
}
