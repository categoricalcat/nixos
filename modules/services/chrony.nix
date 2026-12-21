{ config, lib, ... }:
{
  config = lib.mkIf config.services.chrony.enable {
    services.chrony = {
      servers = [
        "0.nixos.pool.ntp.org"
        "1.nixos.pool.ntp.org"
        "2.nixos.pool.ntp.org"
        "3.nixos.pool.ntp.org"
      ];
      extraConfig = ''
        makestep 1.0 3
      '';
    };
  };
}
