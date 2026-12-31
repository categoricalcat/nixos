{
  lib,
  config,
  inputs,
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
      systemdHardening = (import ./hardening).baseline;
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
  nixpkgs.overlays = (import ../nix/overlays.nix) ++ [ inputs.antigravity.overlays.default ];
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
      MulticastDNS = lib.mkDefault "no";
      LLMNR = lib.mkDefault "no";
      FallbackDNS = lib.mkDefault [ ];
    };
  };

  security.sudo.enable = false;
}
