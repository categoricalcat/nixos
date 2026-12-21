{
  addresses,
  ...
}:
{
  networking = {
    networkmanager = {
      enable = true;
    };

    firewall = {
      checkReversePath = "loose";
      interfaces.${addresses.network.vpn.interface} = {
        allowedTCPPorts = [
          addresses.ssh.listenPort
          addresses.services.llama-cpp.port
          addresses.services.sd-cpp.port
        ];
      };
    };
  };

  systemd.services.NetworkManager-wait-online.enable = false;
}
