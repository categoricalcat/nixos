# Package entrypoint for `update-hashes` (`nix-update -f`).
{
  system ? builtins.currentSystem,
}:
let
  lock = builtins.fromJSON (builtins.readFile ../flake.lock);
  nixpkgs = lock.nodes.${lock.root}.inputs.nixpkgs;
  pkgs = import (fetchTree lock.nodes.${nixpkgs}.locked) {
    inherit system;
    config.allowUnfree = true;
  };
in
{
  adguard-exporter =
    pkgs.callPackage ../modules/services/observe/monitoring/adguard-exporter/package.nix
      { };
  amplitube = pkgs.callPackage ../modules/audio/ik-product-manager.nix { };
  digarr = pkgs.callPackage ../packages/digarr { };
  eslint-env = pkgs.callPackage ../packages/ts-lib/eslint { };
  sdcpp-webui = pkgs.callPackage ../modules/services/ai/sd-cpp-webui.nix { };
  torrent-indexer = pkgs.callPackage ../packages/arr/torrent-indexer.nix { };
  tpm-fido2 = pkgs.callPackage ../packages/tpm-fido2 { };
}
