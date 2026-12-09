{ ... }:

{
  imports = [
    ../../modules/services/ssh
    ../../modules/services/tailscale.nix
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

  yi.ingress.role = "edge";

  # tmpfs root: sweep the persistent disk, not RAM (impermanence plan, Decision 7).
  services.security-monitor = {
    enable = true;
    unownedSweepRoot = "/persist";
  };
  yi.tailscale = {
    routingMode = "both";
    advertiseRoutes = [ "10.42.0.0/24" ];
    ssh = true;
  };

  # yi.netdata = {
  #   childMode = true;
  # };
}
