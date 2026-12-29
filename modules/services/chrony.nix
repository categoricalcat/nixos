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
      # Use kernel 11-minute RTC sync instead of nixpkgs' rtcautotrim 30, which
      # leaves sub-30s hardware RTC drift untrimmed across reboots (breaking
      # Authelia's 3s NTP startup check).
      enableRTCTrimming = false;
      makestep = {
        enable = true;
        threshold = 1.0;
        limit = 3;
      };
      extraConfig = ''
        rtcsync
      '';
    };
  };
}
