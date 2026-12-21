{
  allAddresses,
  ...
}:
{
  services.fprintd.enable = true;

  services.lan-mouse.settings = {
    left = {
      hostname = "${allAddresses.hosts.yitaishi.hostName}.${allAddresses.hosts.yitaishi.network.vpn.domain}";
      activate_on_startup = true;
      ips = [ allAddresses.hosts.yitaishi.network.vpn.ipv4.host ];
    };
    authorized_fingerprints = { };
  };

  yi.tailscale = {
    routingMode = "client";
    exitNodeHost = allAddresses.hosts.yirukou.network.tailscale.ipv4.host;
    ssh = true;
  };

  virtualisation.docker = {
    enable = true;
  };
}
