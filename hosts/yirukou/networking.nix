{ addresses, ... }:

{
  # Interface roles, VLANs, and DHCP ranges live in modules/addresses/hosts.nix.

  imports = [
    ./networking/dhcp.nix
    ./networking/dns-recovery.nix
    ./networking/wans.nix
    ./networking/bridge.nix
    ./networking/sysctl.nix
    ./networking/firewall.nix
    ./networking/untrusted.nix
    ../../modules/networking/sinkhole.nix
    ../../modules/gateway-failover
  ];

  networking = {
    nameservers = addresses.dns.systemNameservers;

    networkmanager.enable = false;
    useNetworkd = true;
    useDHCP = false;
  };

  systemd.network = {
    enable = true;
    wait-online = {
      anyInterface = false;
      timeout = 15;
    };
  };
}
