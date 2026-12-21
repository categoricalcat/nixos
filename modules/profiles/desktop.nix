{
  imports = [
    ./base.nix
    ../../modules/boot-common.nix
    ../../modules/desktop.nix
    ../../modules/dev-certs.nix
    ../../modules/distributed-builds.nix
    ../../modules/fonts.nix
    ../../modules/gaming.nix
    ../../modules/networking/ipv6.nix
    ../../modules/packages
    ../../modules/services/files/nfs/client.nix
    ../../modules/services/identity/ssh
  ];
}
