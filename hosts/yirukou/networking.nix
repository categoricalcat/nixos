{
  addresses,
  lib,
  pkgs,
  ...
}:

let
  fallbackNameservers = map (
    server: lib.removeSuffix "]" (lib.removePrefix "[" (lib.removeSuffix ":53" server))
  ) addresses.dns.fallbackServers;
in
{
  # Interface roles, VLANs, and DHCP ranges live in modules/addresses/hosts.nix.

  imports = [
    ./networking/dhcp.nix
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

  # Recovery path: if the local AdGuard stub is down, append the registry
  # Quad9 fallbacks so a dead local resolver is not a lockout.
  systemd.services.dns-recovery = {
    description = "Restore public DNS fallbacks when local resolvers fail";
    after = [
      "adguardhome.service"
      "network-online.target"
    ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [
      pkgs.dnsutils
      pkgs.coreutils
    ];
    script = ''
      if dig +time=2 +tries=1 @127.0.0.1 aset.love SOA >/dev/null; then
        exit 0
      fi
      ${lib.concatMapStringsSep "\n" (
        ns: "printf 'nameserver %s\\n' ${lib.escapeShellArg ns} >> /etc/resolv.conf"
      ) fallbackNameservers}
    '';
  };
}
