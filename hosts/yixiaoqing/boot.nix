{ lib, ... }:

{

  boot = {
    loader = {
      timeout = 1;
      systemd-boot.configurationLimit = 10;
      grub.enable = false;
    };

    kernelModules = lib.mkAfter [
      "fuse"
      "coretemp"
    ];

    # Lunar Lake (Core Ultra 7 266V / Xe2) uses the `xe` driver (per-chip
    # PSR2/Panel Replay, FBC, SAGV, and DC5/DC6 enabled by default), native
    # S0ix `s2idle` (no S3 hardware), and the kernel's 100 ms NVMe APST budget.
    kernelParams = [ ];
  };
}
