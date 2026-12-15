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
in
{
  baseline = lib.mapAttrsToList (
    name: cfg:
    contract "fleet-baseline" name (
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
      parseIdentity = import ../../../modules/virtualisation/container-identity.nix { inherit lib; };
    in
    lib.map (
      host:
      let
        cfg = self.nixosConfigurations.${host}.config;
        containers = cfg.virtualisation.oci-containers.containers;
        pinnedUids = lib.pipe cfg.users.users [
          (lib.filterAttrs (_: u: u.uid != null && u.uid >= 330 && u.uid <= 399))
          (lib.mapAttrsToList (_: u: u.uid))
        ];
        pinnedGids = lib.pipe cfg.users.groups [
          (lib.filterAttrs (_: g: g.gid != null && g.gid >= 330 && g.gid <= 399))
          (lib.mapAttrsToList (_: g: g.gid))
        ];
        identities = lib.mapAttrs (_: parseIdentity) containers;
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
            lib.optional (
              !lib.elem id.uid pinnedUids
            ) "${name}: uid ${toString id.uid} is not a pinned account uid in 330-399"
            ++ lib.optional (
              !lib.elem id.gid pinnedGids
            ) "${name}: gid ${toString id.gid} is not a pinned group gid in 330-399"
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

  # --- hardening-baseline -----------------------------------------------------
  # Custom long-running units (inventory in modules/hardening.nix) either
  # satisfy every baseline key (scalars equal it, so a stricter scalar is still
  # flagged; RestrictAddressFamilies may be a subset; SystemCallFilter may only
  # append `~` deny groups), carry `minus` with the exact keys they drop/weaken,
  # or are exempt with a reason.
  # Upstream-hardened units are deliberately outside the inventory: this
  # contract guards our attrset spreads, not upstream hardening.
  hardeningBaseline =
    let
      hardening = import ../../../modules/hardening.nix;
      inherit (hardening) baseline;
      baselineKeys = lib.attrNames baseline;
      satisfies =
        sc: k:
        let
          b = baseline.${k};
          v = sc.${k};
        in
        builtins.hasAttr k sc
        && (
          v == b
          || (k == "RestrictAddressFamilies" && builtins.isList v && lib.all (af: lib.elem af b) v)
          || (
            k == "SystemCallFilter"
            && builtins.isList v
            && lib.take (lib.length b) v == b
            && lib.all (lib.hasPrefix "~") (lib.drop (lib.length b) v)
          )
        );
      unitIssues =
        cfg: unit: spec:
        if !builtins.hasAttr unit cfg.systemd.services then
          [ "${unit}: inventoried but not defined on this host" ]
        else if spec ? exempt then
          [ ]
        else
          let
            sc = cfg.systemd.services.${unit}.serviceConfig;
            minus = spec.minus or [ ];
            unknown = lib.filter (k: !builtins.hasAttr k baseline) minus;
            stale = lib.filter (k: builtins.hasAttr k baseline && satisfies sc k) minus;
            violated = lib.filter (k: !satisfies sc k) (lib.subtractLists minus baselineKeys);
          in
          lib.optional (unknown != [ ]) "${unit}: unknown minus keys ${toString unknown}"
          ++ lib.optional (stale != [ ]) "${unit}: minus keys already satisfy baseline ${toString stale}"
          ++ lib.optional (violated != [ ]) "${unit}: missing or weakened baseline keys ${toString violated}";
      hostIssues =
        host:
        let
          cfg = self.nixosConfigurations.${host}.config;
        in
        lib.concatLists (lib.mapAttrsToList (unitIssues cfg) hardening.units.${host});
    in
    lib.map (host: contractIssues "hardening-baseline" host (hostIssues host)) (
      lib.attrNames hardening.units
    );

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
}
