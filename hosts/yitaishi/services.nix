{
  addresses,
  allAddresses,
  lib,
  ...
}:
let
  nodeSettings = allAddresses.monitoring.exporters.node.settings;
in
{
  imports = [
    ../../modules/services/overlay/tailscale.nix
    ../../modules/desktop/lan-mouse.nix
    ../../modules/services/overlay/nordvpn.nix
    ../../modules/services/ai/llama-cpp.nix
    ../../modules/services/ai/sd-cpp.nix
    ../../modules/services/observe/monitoring/promtail.nix
  ];

  yi = {
    mtls.enable = false;
    services.nfsClient.enable = true;
  };

  networking.firewall.extraInputRules = ''
    iifname "${addresses.network.vpn.interface}" ip saddr ${allAddresses.hosts.yifuwuqi.network.vpn.ipv4.host} ip daddr ${addresses.network.vpn.ipv4.host} tcp dport ${toString nodeSettings.port} accept comment "allow yifuwuqi prometheus to scrape node exporter"
  '';

  systemd.services.prometheus-node-exporter = {
    after = [ "tailscaled.service" ];
    wants = [ "tailscaled.service" ];
    unitConfig.StartLimitIntervalSec = 0;
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };

  services = {
    chrony.enable = true;
    openssh.enable = true;
    tailscale.enable = true;
    nordvpn.enable = true;
    vector.enable = true;

    prometheus.exporters.node = {
      enable = true;
      listenAddress = addresses.network.vpn.ipv4.host;
      openFirewall = false;
      inherit (nodeSettings) enabledCollectors port;
      extraFlags = [
        "--collector.systemd.unit-include=^(${lib.concatStringsSep "|" allAddresses.monitoring.aiUnits.yitaishi})[.]service$"
      ];
    };

    llama-cpp-node = {
      enable = true;
      backend = "vulkan";
      sleepIdleSeconds = 900;
      cacheRamMiB = 2048;
      listenAddresses = [
        "127.0.0.1"
        addresses.network.vpn.ipv4.host
      ];
      allowedClients = [
        allAddresses.hosts.yifuwuqi.network.vpn.ipv4.host
        allAddresses.hosts.yirukou.network.vpn.ipv4.host
      ];
    };

    # Clients are SillyTavern on yifuwuqi and `sd-cpp.aset.love` on yirukou, so
    # the listener and the unit's own address filter both name those peers.
    sd-cpp-node = {
      enable = true;
      backend = "vulkan";
      listenAddress = addresses.network.vpn.ipv4.host;
      allowedClients = [
        allAddresses.hosts.yirukou.network.vpn.ipv4.host
        allAddresses.hosts.yifuwuqi.network.vpn.ipv4.host
      ];
    };

    lan-mouse.settings = {
      release_bind = [
        "KeyRightCtrl"
        "KeyRightalt"
      ];
      right = {
        hostname = "${allAddresses.hosts.yixiaoqing.hostName}.${allAddresses.hosts.yixiaoqing.network.vpn.domain}";
        activate_on_startup = true;
        ips = [ allAddresses.hosts.yixiaoqing.network.vpn.ipv4.host ];
      };
    };
  };
}
