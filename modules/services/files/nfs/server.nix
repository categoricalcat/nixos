{
  addresses,
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (addresses.network.tailscale) interface ipv4;
  tsIp = ipv4.host;
  tsCidr = ipv4.cidr;

  shareExportOptions = [
    "rw"
    "sync"
    "no_subtree_check"
    "all_squash"
    "anonuid=${toString config.users.users.yi.uid}"
    "anongid=${toString config.users.groups.yi.gid}"
    # WSL2 NAT / Windows Tailscale rewrites source ports to >=1024; access is
    # already gated to tailscale0 and WireGuard peer identities.
    "insecure"
  ];

  waitTailscaleIp = pkgs.writeShellApplication {
    name = "nfs-wait-tailscale-ip";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.iproute2
    ];
    text = ''
      for _ in $(seq 1 30); do
        if ip -4 -o addr show dev ${lib.escapeShellArg interface} 2>/dev/null | grep -Fq ${lib.escapeShellArg "${tsIp}/"}; then
          exit 0
        fi
        sleep 1
      done
      echo "Timed out waiting for ${tsIp} on ${interface}" >&2
      exit 1
    '';
  };
in
{
  config = lib.mkIf config.services.nfs.server.enable {
    # nixpkgs nfsd.nix and tasks/filesystems/nfs.nix unconditionally enable
    # rpcbind (0.0.0.0:111 / [::]:111 TCP+UDP); NFSv4.2 uses TCP 2049 only.
    services.rpcbind.enable = lib.mkForce false;

    services.nfs = {
      server = {
        hostName = tsIp;
        exports = {
          "/srv/shares" = {
            ${tsCidr} = [
              "ro"
              "fsid=0"
              "crossmnt"
              "root_squash"
              "no_subtree_check"
              "insecure"
            ];
          };
          "/srv/shares/share" = {
            ${tsCidr} = shareExportOptions ++ [ "fsid=1" ];
          };
          "/srv/shares/the.files" = {
            ${tsCidr} = shareExportOptions ++ [ "fsid=2" ];
          };
        };
      };

      settings.nfsd = {
        # Restated because nixpkgs' nfs.nix shallow-merges `nfsd.host` over
        # `nfsd.threads` when `server.hostName` is set.
        threads = 8;
        udp = false;
        vers3 = false;
        vers4 = true;
        "vers4.0" = false;
        "vers4.1" = true;
        "vers4.2" = true;
      };
    };

    systemd = {
      services = {
        nfs-server = {
          wants = [
            "network-online.target"
            "tailscaled.service"
          ];
          after = [
            "network-online.target"
            "tailscaled.service"
          ];
          # After a power cut tailscaled only reaches Running once yirukou and
          # the modem are back (2026-12-15: the 30s wait expired and left NFS
          # down). Restart=on-failure on nfs-server itself is cancelled by
          # upstream's Requires=nfs-mountd.service <-> BindsTo=nfs-server.service
          # cycle when ExecStartPre fails, so retry via OnFailure= instead.
          onFailure = [ "nfs-server-retry.service" ];
          startLimitIntervalSec = 0;
          serviceConfig.ExecStartPre = lib.getExe waitTailscaleIp;
        };
        nfs-server-retry = {
          description = "Retry starting nfs-server after Tailscale IP wait timeout";
          startLimitIntervalSec = 0;
          serviceConfig = {
            Type = "oneshot";
            ExecStart = [
              "${lib.getExe' pkgs.coreutils "sleep"} 30"
              "${lib.getExe' config.systemd.package "systemctl"} start --no-block nfs-server.service"
            ];
          };
        };
        # Mask NFSv2/v3 NLM status daemons: nfs-server.service Wants= them, and
        # rpc-statd Requires= rpcbind.socket (disabled above for NFSv4.2-only).
        rpc-statd.enable = lib.mkForce false;
        rpc-statd-notify.enable = lib.mkForce false;
      };

      tmpfiles.rules = [
        "d /srv/shares 0755 root root -"
        "d /srv/shares/share 0775 yi yi -"
      ];
    };

    fileSystems = {
      # Self-bind so `/srv/shares/share` is a kernel mountpoint (`d_mountpoint`):
      # without a mount boundary under the `fsid=0,ro,crossmnt` pseudo-root,
      # Linux `nfsd` never calls `nfsd_cross_mnt` and serves `share` as `ro,root_squash`.
      "/srv/shares/share" = {
        device = "/srv/shares/share";
        fsType = "none";
        options = [ "bind" ];
      };
      "/srv/shares/the.files" = {
        device = "/home/yi/the.files";
        fsType = "none";
        options = [ "bind" ];
      };
    };
  };
}
