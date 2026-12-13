{
  addresses,
  ...
}:
{
  imports = [
    ./networking/firewall.nix
    ../../modules/networking/sinkhole.nix
    ../../packages/gateway-failover
    ./networking/interfaces/eno1.nix
    ./networking/interfaces/enp4s0.nix
    ./networking/interfaces/wlp2s0.nix
    ./networking/sysctl.nix
  ];

  networking = {
    networkmanager.enable = false;
    useNetworkd = true;
    useDHCP = false;
  };

  services.resolved.settings.Resolve = {
    DNSStubListener = "yes";
    DNSStubListenerExtra = addresses.dns.stubListenAddresses;
    # Emptying this renders `FallbackDNS=` and clears the compiled-in public
    # list, so a lost eno1 leaves no third resolver path behind. That failure
    # is visible: eno1 also carries every LAN-facing service on this host.
    FallbackDNS = [ ];
  };

  systemd.network = {
    enable = true;
    wait-online = {
      enable = true;
      # r8169 1Gbps->100Mbps PHY downshift + IPv6 DAD took 14.9s on cold boot;
      # 25s clears that window cleanly while staying well below the 120s default.
      timeout = 25;
    };
  };
}
