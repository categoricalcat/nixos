{
  self,
  lib,
  addresses,
  contract,
  contractIssues,
  ...
}:
let
  deployNodes = lib.attrNames self.deploy.nodes;
  registryDeployable = lib.attrNames (lib.filterAttrs (_: host: host.deploy) addresses.hosts);
  nixosKeys = lib.attrNames self.nixosConfigurations;
  # ci/deploy.sh reads one shared SSH port, so assert uniformity here.
  deployPorts = lib.map (h: addresses.hosts.${h}.ssh.listenPort) registryDeployable;
  cdWorkflow = builtins.readFile ../../../.forgejo/workflows/cd.yml;
  cdLines = lib.splitString "\n" cdWorkflow;
  # True set equality (missing AND stale hosts) over both workflow_dispatch.inputs
  # and the Resolve target hosts step.
  cdInputHosts =
    lib.sort lib.lessThan
      (lib.foldl'
        (
          acc: line:
          if line == "    inputs:" then
            acc // { inInputs = true; }
          else if acc.inInputs && line != "" && !(lib.hasPrefix "      " line) then
            acc // { inInputs = false; }
          else if acc.inInputs then
            let
              m = builtins.match "      ([a-z0-9-]+):" line;
              key = builtins.head m;
            in
            if
              m != null
              && !lib.elem key [
                "action"
                "all"
              ]
            then
              acc // { hosts = acc.hosts ++ [ key ]; }
            else
              acc
          else
            acc
        )
        {
          inInputs = false;
          hosts = [ ];
        }
        cdLines
      ).hosts;
  cdTargetHosts = lib.sort lib.lessThan (
    lib.concatMap (
      line:
      let
        m = builtins.match "          INPUT_[A-Z0-9_]+: [$][{][{] inputs\\.([a-z0-9-]+) [}][}]" line;
      in
      lib.optional (m != null && builtins.head m != "all") (builtins.head m)
    ) cdLines
  );
in
{
  baseline = lib.mapAttrsToList (
    name: cfg:
    contract "gang-baseline" name (
      !cfg.config.security.sudo.enable
    ) "security.sudo.enable must be false"
  ) self.nixosConfigurations;

  # --- container-identity -----------------------------------------------------
  # Container identity policy: one principal per ID. Every declared container
  # either runs as a numeric identity (user uid:gid or PUID/PGID) pinned in
  # 330-399 on a declared account and group, unique per container, or records
  # why its host-root processes are allowed (rootReason; dual-process images
  # like s6-overlay may carry both). playit pins 347; new container accounts continue from 348;
  # the block sits below the dynamic allocator (400-999) and cannot collide.
  containerIdentity =
    let
      identity = import ../../../modules/virtualisation/container-identity.nix { inherit lib; };
      inherit (identity) parse;
    in
    lib.map (
      host:
      let
        cfg = self.nixosConfigurations.${host}.config;
        containers = cfg.virtualisation.oci-containers.containers;
        pinnedUids = lib.pipe cfg.users.users [
          (lib.filterAttrs (_: u: u.uid != null && u.uid >= identity.min && u.uid <= identity.max))
          (lib.mapAttrsToList (_: u: u.uid))
        ];
        pinnedGids = lib.pipe cfg.users.groups [
          (lib.filterAttrs (_: g: g.gid != null && g.gid >= identity.min && g.gid <= identity.max))
          (lib.mapAttrsToList (_: g: g.gid))
        ];
        identities = lib.mapAttrs (_: parse) containers;
        perContainerIssues =
          name: id:
          let
            hasId = id.uid != null && id.gid != null;
            partialId = (id.uid != null) != (id.gid != null);
          in
          lib.optional partialId "${name}: partial numeric identity (uid=${toString id.uid}, gid=${toString id.gid})"
          ++ lib.optional (
            !partialId && !hasId && id.rootReason == null
          ) "${name}: no numeric user/PUID/PGID and no rootReason"
          ++ lib.optionals hasId (
            lib.optional (!lib.elem id.uid pinnedUids)
              "${name}: uid ${toString id.uid} is not a pinned account uid in ${toString identity.min}-${toString identity.max}"
            ++
              lib.optional (!lib.elem id.gid pinnedGids)
                "${name}: gid ${toString id.gid} is not a pinned group gid in ${toString identity.min}-${toString identity.max}"
          );
        duplicateUids = lib.filterAttrs (_: names: lib.length names > 1) (
          lib.groupBy (name: toString identities.${name}.uid) (
            lib.filter (name: identities.${name}.uid != null) (lib.attrNames identities)
          )
        );
        dupIssues = lib.mapAttrsToList (
          uid: names: "uid ${uid} shared by containers: ${lib.concatStringsSep ", " names}"
        ) duplicateUids;
      in
      contractIssues "container-identity" host (
        lib.concatLists (lib.mapAttrsToList perContainerIssues identities) ++ dupIssues
      )
    ) (lib.attrNames self.nixosConfigurations);

  # --- container-restart-policy -----------------------------------------------
  # Every declared OCI container unit disables start rate limiting and backs off
  # 30s between automatic restarts so transient boot/DNS outages self-heal
  # instead of tripping a permanent start-limit-hit (modules/virtualisation/podman.nix).
  containerRestartPolicy = lib.map (
    host:
    let
      cfg = self.nixosConfigurations.${host}.config;
      perContainerIssues =
        name: c:
        let
          svc = cfg.systemd.services.${c.serviceName} or null;
          uc = if svc != null then svc.unitConfig or { } else { };
          sc = if svc != null then svc.serviceConfig or { } else { };
        in
        if svc == null then
          [ "${name}: missing systemd unit ${c.serviceName}" ]
        else
          lib.optional ((uc.StartLimitIntervalSec or null) != "0")
            "${name} (${c.serviceName}): StartLimitIntervalSec must be \"0\", got ${
              toString (uc.StartLimitIntervalSec or "unset")
            }"
          ++
            lib.optional ((sc.RestartSec or null) != "30s")
              "${name} (${c.serviceName}): RestartSec must be \"30s\", got ${
                toString (sc.RestartSec or "unset")
              }";
    in
    contractIssues "container-restart-policy" host (
      lib.concatLists (lib.mapAttrsToList perContainerIssues cfg.virtualisation.oci-containers.containers)
    )
  ) (lib.attrNames self.nixosConfigurations);

  deployRegistry = [
    (contract "deploy-registry" "flake" (deployNodes == registryDeployable)
      "deploy.nodes ${toString deployNodes} != registry deployable hosts ${toString registryDeployable}"
    )
    (contract "deploy-registry" "flake" (lib.all (h: lib.elem h nixosKeys) deployNodes)
      "deploy nodes missing from nixosConfigurations: ${
        toString (lib.filter (h: !lib.elem h nixosKeys) deployNodes)
      }"
    )
  ];
  deploySshPort = contract "deploy-ssh-port" "flake" (
    deployPorts != [ ] && lib.all (p: p == builtins.head deployPorts) deployPorts
  ) "deployable hosts must share one ssh.listenPort: ${toString deployPorts}";

  cdRegistry = contractIssues "cd-registry" "flake" (
    lib.optional (
      cdInputHosts != registryDeployable
    ) "cd.yml inputs ${toString cdInputHosts} != deployable hosts ${toString registryDeployable}"
    ++ lib.optional (
      cdTargetHosts != registryDeployable
    ) "cd.yml target env ${toString cdTargetHosts} != deployable hosts ${toString registryDeployable}"
  );
}
