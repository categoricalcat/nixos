{ addresses, ... }:

{
  imports = [
    ../../modules/services/ssh
    ../../modules/services/tailscale.nix
    ../../modules/services/cockpit.nix
    ../../modules/services/adguardhome.nix
    ../../modules/services/unbound.nix
    ../../modules/services/valkey.nix
    ../../modules/services/nginx
    # ../../modules/services/monitoring/netdata.nix
    ../../modules/services/monitoring/exporters.nix
    ../../modules/services/monitoring/promtail.nix
    ../../modules/services/monitoring/security-monitor
    ./goaccess.nix
  ];

  yi = {
    ingress.role = "edge";
    cockpit.role = "bridge";

    tailscale = {
      routingMode = "both";
      advertiseRoutes = [ "10.42.0.0/24" ];
      # Router owns the local AdGuard/Unbound DNS stack; MagicDNS would inject a
      # competing resolver on tailscale0.
      acceptDns = false;
      ssh = true;
      udpGroInterfaces = [
        addresses.network.wan.primary.interface
        addresses.network.wan.fallback.interface
        addresses.network.lan.interface
      ]
      ++ addresses.network.lan.ports;
    };
  };

  # tmpfs root: sweep the persistent disk, not RAM (impermanence plan, Decision 7).
  services.security-monitor = {
    enable = true;
    unownedSweepRoot = "/persist";
  };

  # yi.netdata = {
  #   childMode = true;
  # };
}
