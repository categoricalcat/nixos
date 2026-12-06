{
  allAddresses,
  config,
  lib,
  pkgs,
  ...
}:

let
  keys = import ../secrets/keys.nix;
  hostName = config.networking.hostName;
  inherit (allAddresses) hosts;

  localBuild = hosts.${hostName}.nixBuild;
  builderNames = lib.optionals localBuild.useRemoteBuilders (
    lib.pipe hosts [
      (lib.filterAttrs (
        name: host: name != hostName && host.nixBuild.enable && host.nixBuild.remoteBuilder
      ))
      builtins.attrNames
    ]
  );

  clientNames = lib.pipe hosts [
    (lib.filterAttrs (
      name: host: name != hostName && host.nixBuild.enable && host.nixBuild.useRemoteBuilders
    ))
    builtins.attrNames
  ];

  buildMachines = map (
    name:
    let
      remoteBuild = hosts.${name}.nixBuild;
    in
    {
      hostName = name;
      sshUser = "nix-builder";
      # Stage 4d: the build lane presents the PQ host key; targets keep both
      # host pubs authorized until Stage 4e drops classical.
      sshKey = keys.paths.sshHostPqKey;
      protocol = "ssh-ng";
      inherit (remoteBuild) maxJobs speedFactor systems;
      supportedFeatures = [
        "nixos-test"
        "benchmark"
        "big-parallel"
        "kvm"
      ];
      mandatoryFeatures = lib.optionals (remoteBuild.speedFactor < localBuild.speedFactor) [
        "big-parallel"
      ];
    }
  ) builderNames;

  sshHostConfig = lib.concatStringsSep "\n" (
    map (name: ''
      Host ${name}
        HostName ${hosts.${name}.network.vpn.ipv4.host}
        Port ${toString hosts.${name}.ssh.listenPort}
        User nix-builder
        IdentityFile ${keys.paths.sshHostPqKey}
        IdentitiesOnly yes
        StrictHostKeyChecking yes
        ConnectTimeout 3
        ConnectionAttempts 1
    '') builderNames
  );
in
{
  nix = {
    distributedBuilds = builderNames != [ ];
    inherit buildMachines;

    settings = {
      max-jobs = localBuild.maxJobs;
      builders-use-substitutes = true;
      connect-timeout = 5;
      fallback = true;
    }
    // lib.optionalAttrs localBuild.remoteBuilder {
      min-free = 50 * 1024 * 1024 * 1024;
      max-free = 100 * 1024 * 1024 * 1024;
    };
  };

  programs.ssh.extraConfig = lib.mkAfter sshHostConfig;

  environment.systemPackages = lib.optional localBuild.remoteBuilder pkgs.lixPackageSets.lix_2_96.nix-eval-jobs;

  users.users.nix-builder.openssh.authorizedKeys.keys = lib.optionals localBuild.remoteBuilder (
    map (name: keys.hosts.${name}.sshPublicKey) clientNames
    ++ lib.filter (k: k != null) (map (name: keys.hosts.${name}.sshPqPublicKey) clientNames)
  );
}
