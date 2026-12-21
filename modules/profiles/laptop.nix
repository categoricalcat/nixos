{
  imports = [
    ./desktop.nix
    ../../modules/services/lan-mouse.nix
    ../../modules/services/tailscale.nix
    ../../modules/services/tlp.nix
    ../../modules/services/tpm-fido2.nix
  ];
}
