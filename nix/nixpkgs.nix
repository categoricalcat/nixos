# perSystem pkgs (checks, packages, devShells) does not see the NixOS option
# nixpkgs.overlays, so apply the same overlays here. allowUnfree stays off: the
# devshell scopes it per package.
{ inputs, ... }:
{
  perSystem =
    { system, ... }:
    {
      _module.args.pkgs = import inputs.nixpkgs {
        inherit system;
        overlays = import ./overlays.nix;
      };
    };
}
