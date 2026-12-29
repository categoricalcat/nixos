{
  config,
  lib,
  ...
}:

let
  drmDevice = "dev-dri-renderD128.device";
  drmDeps = {
    after = [ drmDevice ];
    wants = [ drmDevice ];
  };
  udevadmBin = lib.getExe' config.systemd.package "udevadm";
in
{
  boot = {
    loader = {
      systemd-boot.configurationLimit = 15;
    };

    initrd = {
      availableKernelModules = lib.mkAfter [
        "sd_mod"
      ];
      systemd.settings.Manager.DefaultTimeoutStopSec = "10s";
    };

    # Headless ext4 root needs no initrd or synchronous stage-2 GPU load: let
    # udevd autoload amdgpu via PCI modalias in parallel with network link-up
    # (~4s saved off sysinit/networkd) while GPU consumers wait on the
    # systemd-tagged render node below.
    kernelModules = lib.mkAfter [
      "nft_masq"
    ];
  };

  services.udev.extraRules = ''
    ACTION!="remove", SUBSYSTEM=="drm", KERNEL=="renderD128", TAG+="systemd"
  '';

  # Tag the live render node before switch-to-configuration restarts jellyfin /
  # llama-cpp on a host booted without the udev rule above.
  system.activationScripts.udevDrmTag = {
    deps = [ "etc" ];
    text = ''
      if [ -S /run/udev/control ] && [ -e /dev/dri/renderD128 ]; then
        ${udevadmBin} control --reload || true
        ${udevadmBin} trigger --subsystem-match=drm --action=change --settle || true
      fi
    '';
  };

  systemd.services = {
    jellyfin = drmDeps;
    llama-cpp = drmDeps;
  };
}
