# Remote Hydra build agent (`hydra-builder`) connecting over Tailscale to
# yifuwuqi's gRPC queue runner with bearer-token authentication.
{
  allAddresses,
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.yi.services.hydra.builder;
  hostName = config.networking.hostName;
  localBuild = allAddresses.hosts.${hostName}.nixBuild;
  yifuwuqi = allAddresses.hosts.yifuwuqi;
  inherit (yifuwuqi.services) hydra;
in
{
  options.yi.services.hydra.builder.enable = lib.mkEnableOption "remote Hydra build agent";

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = localBuild.enable && localBuild.remoteBuilder;
        message = "modules/services/ci/hydra/builder.nix: ${hostName} must be marked nixBuild.remoteBuilder in modules/addresses/hosts.nix";
      }
    ];

    sops.secrets."tokens/hydra-builder" = {
      owner = "hydra-builder";
      group = "hydra";
      mode = "0400";
      restartUnits = [ "hydra-builder.service" ];
    };

    services.hydra-builder = {
      enable = true;
      package = pkgs.hydra-builder.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./store-transfer-deadlock.patch ];
      });
      queueRunnerAddr = "http://${yifuwuqi.network.tailscale.ipv4.host}:${toString hydra.grpcPort}";
      authorizationFile = config.sops.secrets."tokens/hydra-builder".path;
      settings = {
        inherit (localBuild)
          systems
          maxJobs
          speedFactor
          buildDirAvailThreshold
          storeAvailThreshold
          ;
        supportedFeatures = [
          "nixos-test"
          "benchmark"
          "big-parallel"
          "kvm"
        ];
      };
    };
  };
}
