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
      # OpenSSH on tailscale0 is opened by modules/services/tailscale.nix;
      # llama-cpp is scoped to allowedClients via extraInputRules.
      interfaces.${addresses.network.vpn.interface} = {
        allowedTCPPorts = [
          addresses.services.sd-cpp.port
        ];
      };
    };
  };

  systemd.services.NetworkManager-wait-online.enable = false;
}
