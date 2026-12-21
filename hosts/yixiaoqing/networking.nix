{
  addresses,
  ...
}:
{
  networking = {
    networkmanager = {
      enable = true;
      wifi = {
        powersave = true;
      };
    };

    wireless.iwd = {
      enable = false;
      settings = {
        General = {
          EnableNetworkConfiguration = false;
        };
      };
    };

    firewall = {
      checkReversePath = "loose";
      interfaces.${addresses.network.vpn.interface} = {
        allowedTCPPorts = [ addresses.ssh.listenPort ];
      };
    };
  };

  systemd.services.NetworkManager-wait-online.enable = false;
}
