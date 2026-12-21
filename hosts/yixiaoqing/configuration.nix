{
  pkgs,
  inputs,
  lib,
  global,
  ...
}:

let
  monitors = [
    {
      name = "eDP-1";
      mode = "2880x1800@60";
      scale = 1.5;
      transform = "normal";
      position = {
        x = 1280;
        y = 0;
      };
    }
  ];
  mkHome = import ../../modules/home-manager.nix;
in
{
  imports = [
    ../../modules/profiles/laptop.nix
    ./boot.nix
    ./hardware.nix
    ./power.nix
    ./networking.nix
    ./services.nix
    ./storage.nix
  ];

  system.stateVersion = global.version;

  host = {
    desktopEnvironment = "umbriel";
    desktopShell = "noctalia";
    workd = true;
  };

  home-manager = mkHome {
    inherit
      inputs
      monitors
      ;
    keyboardProfile = "br";
    stateVersion = global.homeVersion;
    enableWorkd = true;
  };

  desktop = {
    keyboard = "br";
    inherit monitors;
  };

  nixpkgs.config = {
    cudaSupport = false;
    rocmSupport = false;
  };

  environment.systemPackages = [ pkgs.gnome-control-center ];
  security = {
    # Disabled so Chrome defaults to QR-code (caBLE/hybrid) passkeys: tpm-fido
    # returns CTAP2_ERR_NO_CREDENTIALS without waiting for user presence, which
    # aborts Chrome's WebAuthn dialog before the QR flow can be used.
    tpm-fido2.enable = false;
    polkit.enable = true;
    pam.services = {
      login.fprintAuth = lib.mkDefault true;
      gdm-fingerprint.fprintAuth = true;
    };
  };

  hardware = {
    enableRedistributableFirmware = true;
    cpu.intel.updateMicrocode = true;
    intel-gpu-tools.enable = true;

    bluetooth = {
      enable = true;
      powerOnBoot = false;
    };

    graphics = {
      enable = true;
      enable32Bit = true;
      extraPackages = [
        pkgs.intel-media-driver
        pkgs.intel-compute-runtime
        pkgs.vpl-gpu-rt
      ];
    };
  };

  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 100;
    priority = 100;
  };

  boot.kernel.sysctl = {
    "vm.swappiness" = 180;

    # Avoid aggressive watermark boosting that can over-reclaim with zram.
    "vm.watermark_boost_factor" = 0;

    # Keep the kernel's free-memory watermark scaling conservative.
    "vm.watermark_scale_factor" = 100;

    # Swap individual pages instead of clustering reads around zram.
    "vm.page-cluster" = 0;
  };

}
