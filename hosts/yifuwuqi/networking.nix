{
  addresses,
  allAddresses,
  lib,
  ...
}:
let
  yirukou = allAddresses.hosts.yirukou;
in
{
  imports = [
    ./networking/firewall.nix
    ../../modules/networking/dns-recovery.nix
    ../../modules/networking/sinkhole.nix
    ../../modules/gateway-failover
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

  # Global DoT upstreams (rather than per-link eno1 Domains=~.) so
  # dns-recovery's runtime drop-in cleanly overrides the primary when yirukou
  # DNS fails even while eno1 still has carrier.
  services.resolved.settings.Resolve = {
    DNS = map (
      addr: "${if lib.hasInfix ":" addr then "[${addr}]" else addr}:853#dns.${allAddresses.baseDomain}"
    ) addresses.dns.lanUpstreams;
    DNSOverTLS = "yes";
    DNSStubListener = "yes";
    DNSStubListenerExtra = addresses.dns.stubListenAddresses;
    # Emptying this renders `FallbackDNS=` and clears the compiled-in public
    # list so there is no unauthenticated plaintext fallback.
    FallbackDNS = [ ];
  };

  yi.networking.dnsRecovery = {
    enable = true;
    after = [ "network-online.target" ];
    fallbackServers = yirukou.dns.fallbackServers;
    # Probe yirukou's DoT listener directly (not via resolved) so the result
    # does not depend on whether the Quad9 drop-in is active. The random label
    # misses AdGuard's cache, which keeps answering known names for up to an
    # hour after Unbound dies, so NXDOMAIN proves TLS, AdGuard and Unbound.
    probeScript = ''
      rcode NXDOMAIN +tls +tls-hostname=dns.${allAddresses.baseDomain} +tls-ca \
        @${yirukou.network.lan.ipv4.host} -p 853 "dns-recovery-$RANDOM.lan" A
    '';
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
