{
  addresses,
  config,
  lib,
  pkgs,
  ...
}:

let
  ts = addresses.network.tailscale;
  tsIp = ts.ipv4.host;
  tsIface = ts.interface;
  tsCidr = ts.ipv4.cidr;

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
        if ip -4 -o addr show dev ${lib.escapeShellArg tsIface} | grep -Fq ${lib.escapeShellArg "${tsIp}/"}; then
          exit 0
        fi
        sleep 1
      done
      echo "Timed out waiting for ${tsIp} on ${tsIface}" >&2
      exit 1
    '';
  };
in
{
  services.nfs = {
    server = {
      enable = true;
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
    services.nfs-server = {
      wants = [
        "network-online.target"
        "tailscaled.service"
      ];
      after = [
        "network-online.target"
        "tailscaled.service"
      ];
      serviceConfig.ExecStartPre = lib.getExe waitTailscaleIp;
    };

    tmpfiles.rules = [
      "d /srv/shares 0755 root root -"
      "d /srv/shares/share 0775 yi yi -"
    ];
  };

  fileSystems."/srv/shares/the.files" = {
    device = "/home/yi/the.files";
    fsType = "none";
    options = [ "bind" ];
  };
}
