{
  addresses,
  ...
}:

let
  inherit (addresses.network.wan) primary fallback;
in
{
  systemd.network.networks = {
    "10-${primary.interface}" = {
      matchConfig.Name = primary.interface;
      networkConfig = {
        DHCP = "ipv4";
        IPv6AcceptRA = "no";
        LinkLocalAddressing = "no";
      };
      dhcpV4Config = {
        RouteMetric = primary.routeMetric;
        UseDNS = false;
        UseRoutes = false;
      };
      # Do not block network-online.target on WAN DHCP: LAN infrastructure
      # only needs br0 up, and wan-monitor converges the default route once
      # the modem hands out a lease.
      linkConfig.RequiredForOnline = "no";
    };

    "11-${fallback.interface}" = {
      matchConfig.Name = fallback.interface;
      networkConfig = {
        DHCP = "ipv4";
        IPv6AcceptRA = "no";
        LinkLocalAddressing = "no";
      };
      dhcpV4Config = {
        RouteMetric = fallback.routeMetric;
        UseDNS = false;
        UseRoutes = false;
        # networkd owns the fallback default route and restores it with every
        # lease; the primary's belongs to wan-monitor (see
        # modules/gateway-failover/default.nix).
        UseGateway = true;
      };
      linkConfig.RequiredForOnline = "no";
    };
  };
}
