# Main NixOS Configuration (host: yifuwuqi)

{
  inputs,
  global,
  ...
}:

let
  mkHome = import ../../modules/home-manager.nix;
in
{
  imports = [
    ../../modules/profiles/server.nix
    ./hardware.nix
    ./boot.nix
    ./networking.nix
    ./services.nix
    ./storage.nix
    ./oom.nix
  ];

  security.fido2.enable = true;

  system.stateVersion = global.version;

  home-manager = mkHome {
    inherit inputs;
    stateVersion = global.homeVersion;
    enableWorkd = true;
  };

  host.workd = true;

  services.nix-access-tokens.enable = true;

  yi.ssh.permitRootKeyLogin = true;

  hardware = {
    enableRedistributableFirmware = true;
    cpu.amd.updateMicrocode = true;
  };

  # Mesa main (chaotic-nyx, binary-cached) as the default driver set: the
  # llama.cpp Vulkan backend runs on its RADV ICD (gfx1035). The module's
  # fallbackSpecialisation keeps a stable-mesa boot entry for recovery from
  # upstream regressions.
  chaotic.mesa-git.enable = true;

  system.nixos.tags = [ "mesa-git" ];

  security.tpm2 = {
    enable = true;
  };

  zramSwap = {
    enable = true;
    priority = 100;
    memoryPercent = 100;
    algorithm = "zstd";
  };

  # Measured contention fixes:
  # CI and build bursts starved interactive and media load, so they yield CPU
  # and disk weight under contention, and per-build parallelism is capped to 4
  # threads on this 8C/16T box so single derivations cannot saturate all cores.
  nix.settings.cores = 4;

  systemd = {
    # Bound shutdown for units without explicit TimeoutStopSec (postgresql and
    # podman-* keep their explicit 2min budgets).
    settings.Manager.DefaultTimeoutStopSec = "15s";
    user.settings.Manager.DefaultTimeoutStopSec = "10s";
    services = {
      "user@".serviceConfig.TimeoutStopSec = "15s";
      nix-daemon.serviceConfig = {
        CPUWeight = 50;
        IOWeight = 50;
      };
    };
  };

}
