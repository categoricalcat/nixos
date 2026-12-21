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

  escapedMountUnits = map (name: utils.escapeSystemdPath "/mnt/nfs/${name}") shares;
  automountUnitNames = map (unit: "${unit}.automount") escapedMountUnits;
  mountUnitNames = map (unit: "${unit}.mount") escapedMountUnits;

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
        mount_unit="''${unit%.automount}.mount"
        if systemctl is-failed "$unit" >/dev/null 2>&1; then
          systemctl reset-failed "$unit" "$mount_unit"
          systemctl restart "$unit"
        elif systemctl is-failed "$mount_unit" >/dev/null 2>&1; then
          systemctl reset-failed "$mount_unit"
        fi
      done
    '';
  };
in
{
  options.yi.services.nfsClient.enable = lib.mkEnableOption "NFSv4.2 mounts of the yifuwuqi shares";

  config = lib.mkIf config.yi.services.nfsClient.enable {
    boot.supportedFilesystems = [ "nfs" ];

    # nixpkgs tasks/filesystems/nfs.nix unconditionally enables rpcbind
    # (0.0.0.0:111 / [::]:111 TCP+UDP); NFSv4.2 clients use TCP 2049 only.
    services.rpcbind.enable = lib.mkForce false;

    fileSystems = lib.mergeAttrsList (
      map (name: {
        "/mnt/nfs/${name}" = {
          device = "${serverIp}:/${name}";
          fsType = "nfs";
          options = mountCommonOptions;
        };
      }) shares
    );

    systemd = {
      services = {
        "user@" = {
          after = mountUnitNames ++ automountUnitNames;
        };

        # Mask NFSv2/v3 NLM status daemons pulled by nfs-client.target;
        # rpcbind.socket is disabled above for NFSv4.2-only clients.
        rpc-statd.enable = lib.mkForce false;
        rpc-statd-notify.enable = lib.mkForce false;

        nfs-mounts-recover = {
          description = "Recover failed NFS automount units";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe recoverScript;
          };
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
  };
}
