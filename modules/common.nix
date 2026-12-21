{
  lib,
  config,
  ...
}:

{
  _module.args =
    let
      allAddresses = import ./addresses.nix;
    in
    {
      inherit allAddresses;
      # yichuang is intentionally absent from the full-host registry.
      addresses = allAddresses.hosts.${config.networking.hostName} or { };
      systemdHardening = (import ./hardening.nix).baseline;
    };

  imports = [
    ./nix-ld.nix
    ./host.nix
    ./maintenance.nix
    ./server-mode.nix
    ./services/chrony.nix
    ./services/kmscon.nix
    ../docs/service.nix
  ];

  nixpkgs.config = {
    allowUnfree = true;
  };
  nixpkgs.overlays = import ../nix/overlays.nix;
  environment.defaultPackages = lib.mkForce [ ];

  systemd.tmpfiles.rules = [
    "d /tmp/ai 1777 root root 1d -"
  ];

  services.resolved = {
    enable = lib.mkDefault true;
    settings.Resolve = {
      DNSStubListener = lib.mkDefault "no";
      DNSSEC = lib.mkDefault "no";
      Cache = lib.mkDefault "no";
    };
  };

  security.sudo.enable = false;
}
