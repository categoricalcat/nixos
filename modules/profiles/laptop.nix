{
  imports = [
    ./desktop.nix
    ../../modules/desktop/lan-mouse.nix
    ../../modules/services/overlay/tailscale.nix
    ../../modules/desktop/tlp.nix
    ../../modules/services/identity/tpm-fido2.nix
  ];
}
