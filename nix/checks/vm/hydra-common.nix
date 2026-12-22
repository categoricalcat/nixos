# Fixtures shared by the Hydra VM tests.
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

  # Coordinator with a loopback queue runner and a signed Harmonia cache.
  cacheCoordinator =
    { config, ... }:
    {
      networking.firewall.allowedTCPPorts = [
        5000
        config.services.hydra.queueRunner.grpc.port
      ];
      services = {
        hydra = {
          adHoc.enable = lib.mkForce false;
          queueRunner.grpc.address = "127.0.0.1";
        };
        hydra-builder.queueRunnerAddr = lib.mkForce "http://127.0.0.1:${toString config.services.hydra.queueRunner.grpc.port}";
        harmonia.cache = {
          enable = true;
          signKeyPaths = [ "/run/cache-keys/secret" ];
          settings = {
            bind = "192.168.1.1:5000";
            priority = 35;
            real_nix_store = "/nix/store";
            nix_db_path = "/var/lib/nix-cache/db.sqlite";
          };
        };
      };
      systemd = {
        tmpfiles.rules = [
          "d /var/lib/nix-cache 0755 hydra hydra -"
          "d /nix/var/nix/gcroots/hydra-cache 0755 hydra hydra -"
          "d /run/cache-keys 0700 root root -"
        ];
        sockets.harmonia.socketConfig.FreeBind = true;
        services.harmonia.serviceConfig.ReadOnlyPaths = [ "/var/lib/nix-cache" ];
      };
    };

  # usage: hydra-put-jobset <jobset> <flake-uri> [check-interval] [keepnr]
  hydraPutJobset = pkgs.writeShellApplication {
    name = "hydra-put-jobset";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      jobset="$1"
      flake_uri="$2"
      interval="''${3:-60}"
      keepnr="''${4:-1}"
      url=http://127.0.0.1:3000
      cookie=/run/hydra-test-cookie.txt
      if [ ! -f "$cookie" ]; then
        curl --fail --silent --show-error --referer "$url" \
          -H "Accept: application/json" -H "Content-Type: application/json" \
          -c "$cookie" \
          -d '{"username":"admin","password":"admin"}' \
          -X POST "$url/login"
        curl --fail --silent --show-error --referer "$url" \
          -H "Accept: application/json" -H "Content-Type: application/json" \
          -b "$cookie" \
          -d '{"displayname":"CI","enabled":"1","visible":"1"}' \
          -X PUT "$url/project/ci"
      fi
      curl --fail --silent --show-error --referer "$url" \
        -H "Accept: application/json" -H "Content-Type: application/json" \
        -b "$cookie" \
        -d @- \
        -X PUT "$url/jobset/ci/$jobset" <<EOF
      {
        "description": "Locked flake $jobset",
        "checkinterval": "$interval",
        "enabled": "1",
        "visible": "1",
        "keepnr": "$keepnr",
        "type": 1,
        "flake": "$flake_uri"
      }
      EOF
      # With polling off, nothing evaluates until pushed.
      if [ "$interval" = 0 ]; then
        curl --fail --silent --show-error --referer "$url" \
          -H "Accept: application/json" \
          -b "$cookie" \
          -X POST "$url/api/push?jobsets=ci:$jobset" >/dev/null
      fi
    '';
  };
}
