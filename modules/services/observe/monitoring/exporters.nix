{
  allAddresses,
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (allAddresses) monitoring;
  monitoringLib = import ./lib.nix;
  hostName = config.networking.hostName;
  exporterMetadata = monitoring.exporters;

  serviceAvailable =
    name:
    if name == "nginx" then
      config.services.nginx.enable
    else if name == "fail2ban" then
      config.services.fail2ban.enable
    else if name == "postgres" then
      config.services.postgresql.enable
    else if name == "adguard" then
      config.services.adguardhome.enable
    else if name == "unbound" then
      config.services.unbound.enable
    else if name == "redis" then
      config.services.redis.servers ? "" && config.services.redis.servers."".enable
    else
      true;

  enabledHere =
    name: spec:
    serviceAvailable name && lib.elem hostName (monitoringLib.resolveHosts monitoring spec.hosts);

  enabledExporters = lib.filterAttrs enabledHere exporterMetadata;

  # Ping every peer except this host itself, over the families that have a
  # path (internet v6 only once `ipv6Egress` is true).
  smokepingPeers = builtins.filter (peer: peer.name != hostName) monitoring.probePeers;
  smokepingHosts =
    map (peer: peer.v4) smokepingPeers
    ++ map (peer: peer.v6) (
      builtins.filter (
        peer: peer ? v6 && (monitoring.ipv6Egress || peer.scope != "internet")
      ) smokepingPeers
    );

  mkExporter =
    name: spec:
    {
      enable = true;
      # Every exporter is reached only through the mTLS ingress on loopback, so
      # none binds a LAN address and none needs a firewall hole.
      listenAddress = "127.0.0.1";
      openFirewall = false;
    }
    // (spec.settings or { })
    // lib.optionalAttrs (name == "postgres") {
      # Postgres is socket-only with peer auth, so scrape through the socket
      # as the local postgres superuser instead of TCP with a password.
      runAsLocalSuperUser = true;
      dataSourceName = "postgresql:///postgres?host=${(monitoringLib.getCentralHost allAddresses).services.postgresql.socketDir}";
    }
    // lib.optionalAttrs (name == "smokeping") { hosts = smokepingHosts; };
in
{
  options.yi.services.prometheusExporters.enable =
    lib.mkEnableOption "Prometheus exporters selected by the monitoring registry";

  imports = [ ./adguard-exporter ];

  config = lib.mkIf config.yi.services.prometheusExporters.enable {
    services = {
      nginx.statusPage = lib.mkIf (enabledHere "nginx" exporterMetadata.nginx) true;

      prometheus.exporters = lib.mapAttrs mkExporter enabledExporters;
    };

    # pro-bing drops a target forever when its first sendmsg returns ENETUNREACH.
    # network-online is LAN-only on the scrape hosts, so fail the start until an
    # IPv4 default route exists and let Restart= try again. `+` runs the check
    # outside RestrictAddressFamilies (ip uses netlink).
    systemd.services = lib.mkIf (enabledHere "smokeping" exporterMetadata.smokeping) {
      prometheus-smokeping-exporter = monitoringLib.mkWantsAfter [ "network-online.target" ] // {
        serviceConfig = {
          RestartSec = "5s";
          ExecStartPre = "+${pkgs.writeShellScript "smokeping-require-default-route" ''
            ${lib.getExe' pkgs.iproute2 "ip"} -4 route show default | ${lib.getExe' pkgs.gnugrep "grep"} -q '^default '
          ''}";
        };
      };
    };
  };
}
