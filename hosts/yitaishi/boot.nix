{
  pkgs,
  lib,
  ...
}:

{
  # zen 7.3.4 (linuxPackages_zen) panics before journald on this host; the
  # vanilla kernel of the same version boots.
  # musnix.kernel.realtime (modules/audio) derives boot.kernelPackages from this
  # package set with PREEMPT_RT enabled, so it is set here, not on boot.kernelPackages.
  musnix.kernel.packages = pkgs.linuxPackages_latest;
  # system.boot.loader.kernelFile = "vmlinuz";

  # Bypasses the CAP_SYS_NICE check in AMDGPU to enable high-priority contexts
  # (asynchronous reprojection) inside the unprivileged Steam bubblewrap sandbox.
  # NOTE: Enabling this will trigger a full kernel build from source.
  #
  # boot.kernelPatches = [
  #   {
  #     name = "amdgpu-ignore-ctx-privileges";
  #     patch = pkgs.fetchpatch {
  #       name = "cap_sys_nice_begone.patch";
  #       url = "https://github.com/Frogging-Family/community-patches/raw/master/linux61-tkg/cap_sys_nice_begone.mypatch";
  #       hash = "sha256-Y3a0+x2xvHsfLax/uwycdJf3xLxvVfkfDVqjkxNaYEo=";
  #     };
  #   }
  # ];

  boot = {
    loader = {
      timeout = 1;
      systemd-boot.configurationLimit = 10;
      systemd-boot.enable = lib.mkForce false;
      grub.enable = false;
    };

    lanzaboote = {
      enable = true;
      pkiBundle = "/var/lib/sbctl";
    };

    initrd = {
      # Drop nixpkgs's ~25 legacy storage/USB1/HID defaults and forced dm_mod;
      # keep NVMe root (from hardware.nix/btrfs.nix) and X670 USB emergency keyboard.
      includeDefaultModules = false;
      availableKernelModules = {
        # Beat nixos-generate-config's list in hardware.nix (unneeded on NVMe-only root).
        ahci = lib.mkForce false;
        usb_storage = lib.mkForce false;
        sd_mod = lib.mkForce false;
        xhci_pci_prom21 = true;
        hid_generic = true;
      };
      systemd = {
        settings.Manager = {
          DefaultTimeoutStopSec = "10s";
        };
        tpm2.enable = false;
      };
    };

    kernelModules = lib.mkAfter [
      "fuse"
      "k10temp"
      "nct6775"
    ];

    kernelParams = [
      "amd_pstate=active"
      "8250.nr_uarts=0"
    ];

    extraModprobeConfig = ''
      options snd_usb_audio implicit_fb=1
    '';
  };

  environment.systemPackages = [ pkgs.sbctl ];
}
