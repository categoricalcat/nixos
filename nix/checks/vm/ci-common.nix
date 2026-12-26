# Fixtures shared by the CI / cache / CD VM tests.
{ pkgs, lib }:
{
  # Lock for the inputless fixture flakes.
  flakeLock = pkgs.writeText "flake.lock" ''
    {
      "nodes": { "root": { "inputs": {} } },
      "root": "root",
      "version": 7
    }
  '';

  nixModule = {
    nix = {
      enable = true;
      package = lib.mkForce pkgs.nix;
      settings = {
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        substituters = lib.mkForce [ ];
      };
    };
  };

  lanModule = address: {
    virtualisation.vlans = [ 1 ];
    networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
      {
        inherit address;
        prefixLength = 24;
      }
    ];
  };

  # Standalone coordinator with nix-builder account, keep-outputs/derivations,
  # and an isolated Ed25519-signed Harmonia binary cache (no Hydra).
  cacheCoordinator = {
    networking.firewall.allowedTCPPorts = [ 5000 ];
    nix.settings = {
      keep-outputs = true;
      keep-derivations = true;
      trusted-users = [
        "root"
        "nix-builder"
      ];
    };
    users = {
      groups.nix-builder = { };
      users.nix-builder = {
        isSystemUser = true;
        group = "nix-builder";
        home = "/var/lib/nix-builder";
        createHome = true;
        shell = pkgs.bash;
      };
    };
    services.harmonia.cache = {
      enable = true;
      signKeyPaths = [ "/run/cache-keys/secret" ];
      settings = {
        bind = "192.168.1.1:5000";
        priority = 35;
        real_nix_store = "/nix/store";
        nix_db_path = "/var/lib/nix-cache/db.sqlite";
      };
    };
    systemd = {
      tmpfiles.rules = [
        "d /var/lib/nix-cache 0755 nix-builder nix-builder -"
        "d /nix/var/nix/gcroots/nix-cache 0755 nix-builder nix-builder -"
        "d /nix/var/nix/gcroots/ci-runs 0755 nix-builder nix-builder 1d"
        "d /var/lib/nix-builder/ci-runs 0755 nix-builder nix-builder 1d"
        "d /var/lib/nix-builder/locks 0755 nix-builder nix-builder -"
        "d /run/cache-keys 0700 root root -"
      ];
      sockets.harmonia.socketConfig.FreeBind = true;
      services.harmonia.serviceConfig.ReadOnlyPaths = [ "/var/lib/nix-cache" ];
    };
  };
}
