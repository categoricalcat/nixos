{
  allAddresses,
  config,
  lib,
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

  # Break speed ties by hostname so each job class follows a strict order.
  rank = name: [
    hosts.${name}.nixBuild.speedFactor
    name
  ];
  buildMachines = map (
    name:
    let
      remoteBuild = hosts.${name}.nixBuild;
    in
    {
      hostName = name;
      sshUser = "nix-builder";
      # Stage 4e: the build lane presents the PQ host key; targets
      # authorize only PQ host pubs.
      sshKey = keys.paths.sshHostPqKey;
      protocol = "ssh-ng";
      inherit (remoteBuild)
        maxJobs
        speedFactor
        systems
        ;
      # Keep reciprocal routes disjoint. NixOS adds mandatory features to supported ones.
      supportedFeatures =
        if localBuild.remoteBuilder then
          lib.remove "big-parallel" remoteBuild.supportedFeatures
        else
          remoteBuild.supportedFeatures;
      mandatoryFeatures = lib.optional (
        localBuild.remoteBuilder && rank name > rank hostName
      ) "big-parallel";
    }
  ) builderNames;

  sshHostConfig = lib.concatStringsSep "\n" (
    map (name: ''
      Match User nix-builder Host ${name}
        HostName ${hosts.${name}.network.vpn.ipv4.host}
        Port ${toString hosts.${name}.ssh.listenPort}
        IdentityFile ${keys.paths.sshHostPqKey}
        IdentitiesOnly yes
        StrictHostKeyChecking yes
        BatchMode yes
        RequestTTY no
        ConnectTimeout 3
        ConnectionAttempts 1
        ServerAliveInterval 15
        ServerAliveCountMax 2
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
      # Keep below yifuwuqi's ~30 GiB trough during concurrent heavy builds so
      # auto-GC does not stall active store imports on /nix/var/nix/gc.lock.
      min-free = 15 * 1024 * 1024 * 1024;
      max-free = 35 * 1024 * 1024 * 1024;
    };
  };

  programs.ssh.extraConfig = lib.mkIf (builderNames != [ ]) (lib.mkBefore sshHostConfig);

  users.users.nix-builder.openssh.authorizedKeys.keys = lib.optionals localBuild.remoteBuilder (
    lib.filter (k: k != null) (map (name: keys.hosts.${name}.sshPqPublicKey) clientNames)
  );
}
