{
  imports = [
    ../../users/users.nix
    ../../secrets/sops.nix
    ../../modules/common.nix
    ../../modules/locale.nix
    ../../modules/nix-settings.nix
    ../../modules/server-settings.nix
    ../../modules/networking/ipv6.nix
  ];
}
