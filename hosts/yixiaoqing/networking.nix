_: {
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

    # OpenSSH and lan-mouse ports on tailscale0 are declared by their modules.
    firewall = {
      checkReversePath = "loose";
    };
  };

  systemd.services.NetworkManager-wait-online.enable = false;
}
