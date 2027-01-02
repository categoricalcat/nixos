{
  allAddresses,
  lib,
  ...
}:
{
  services = {
    chrony.enable = true;
    fprintd.enable = true;
    openssh.enable = true;
    printing.enable = false;
    tailscale.enable = true;

    lan-mouse.settings = {
      left = {
        hostname = "${allAddresses.hosts.yitaishi.hostName}.${allAddresses.hosts.yitaishi.network.vpn.domain}";
        activate_on_startup = true;
        ips = [ allAddresses.hosts.yitaishi.network.vpn.ipv4.host ];
      };
      authorized_fingerprints = { };
    };
  };

  yi.services.nfsClient.enable = true;

  # Unmount idle NFSv4.2 shares so roaming battery sessions drop TCP lease
  # renewals, and override `nfs/client.nix`'s 30s recovery poll (`mkForce` is
  # required because `nfs/client.nix` sets `OnUnitActiveSec` at normal priority).
  fileSystems = lib.genAttrs [ "/mnt/nfs/share" "/mnt/nfs/the.files" ] (_: {
    options = [ "x-systemd.idle-timeout=5min" ];
  });
  systemd.timers.nfs-mounts-recover.timerConfig = {
    OnUnitActiveSec = lib.mkForce "5min";
    AccuracySec = lib.mkForce "2min";
  };

  yi.tailscale = {
    routingMode = "client";
    exitNodeHost = allAddresses.hosts.yirukou.network.tailscale.ipv4.host;
    ssh = true;
  };

  virtualisation.docker = {
    enable = true;
    enableOnBoot = false;
  };
}
