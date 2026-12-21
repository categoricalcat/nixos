{ lib, ... }:
{
  imports = [
    ./shell.nix
    ../programs/git.nix
    ../programs/ssh
  ];

  # Priority 101 yields to the NixOS home-manager module, which sets these from
  # users.users.root, while keeping a root default for standalone evaluation.
  home = {
    username = lib.mkOverride 101 "root";
    homeDirectory = lib.mkOverride 101 "/root";
  };
}
