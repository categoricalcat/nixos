{
  allAddresses,
  ...
}:
{
  services = {
    chrony.enable = true;
    fprintd.enable = true;
    openssh.enable = true;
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

  yi.tailscale = {
    routingMode = "client";
    exitNodeHost = allAddresses.hosts.yirukou.network.tailscale.ipv4.host;
    ssh = true;
  };

  virtualisation.docker = {
    enable = true;
  };
}
