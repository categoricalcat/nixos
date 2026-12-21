# WSL-specific configuration module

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
    ../../modules/profiles/wsl.nix
    ./hardware.nix
    ./boot.nix
    ./networking.nix
    ./services.nix
    ./storage.nix
  ];

  system.stateVersion = global.version;
  wsl.defaultUser = "yi";
  wsl.enable = true;

  nixpkgs.config = {
    cudaSupport = false;
    rocmSupport = true;
  };

  home-manager = mkHome {
    inherit inputs;
    stateVersion = global.homeVersion;
  };

  nixpkgs.hostPlatform = "x86_64-linux";
}
