{
  imports = [
    ../../modules/services/nfs/client.nix
    ../../secrets/sops.nix
    ../../modules/common.nix
    ../../modules/nix-settings.nix
    ../../modules/packages
    ../../modules/locale.nix
    ../../modules/fonts.nix
    ../../users/users.nix
  ];
}
