{
  addresses,
  config,
  ...
}:

{
  # Interface roles, VLANs, and DHCP ranges come from the address registry.

  imports = [
    ./networking/dhcp.nix
    ./networking/wans.nix
    ./networking/bridge.nix
    ./networking/sysctl.nix
    ./networking/firewall.nix
    ./networking/untrusted.nix
    ../../modules/networking/dns-recovery.nix
    ../../modules/networking/sinkhole.nix
    ../../modules/gateway-failover
  ];

  networking = {
    nameservers = addresses.dns.systemNameservers;

    networkmanager.enable = false;
    useNetworkd = true;
    useDHCP = false;
  };

  yi.networking.dnsRecovery = {
    enable = true;
    after = [
      "adguardhome.service"
      "unbound.service"
    ];
    fallbackServers = addresses.dns.fallbackServers;
    # Probe both loopback families on AdGuard (yirukou.lan A exercises AGH ->
    # Unbound authoritative .lan) and Unbound directly (. SOA from serve-expired
    # cache) so a dead Unbound behind AGH's optimistic cache still trips recovery.
    probeScript = ''
      rcode NOERROR @::1 yirukou.lan A &&
        rcode NOERROR @127.0.0.1 yirukou.lan A &&
        rcode NOERROR -p ${toString config.services.unbound.settings.server.port} @127.0.0.1 . SOA
    '';
  };

  systemd.network = {
    enable = true;
    wait-online = {
      anyInterface = false;
      timeout = 15;
    };
  };
}
