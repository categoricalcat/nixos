# Systemd hardening and confinement contracts:
# - hardening-baseline: inventoried custom units satisfy modules/hardening.nix
#   baseline (or record exact non-stale minus/exempt exceptions).
# - hardening-completeness: every enabled, non-template, non-oneshot/dbus unit
#   (outside systemd-/podman-/docker-/nix-/acme-) pulled in by target deps or
#   an enabled timer is in hardening.units or upstreamAllowlist, with no stale
#   rows or unknown allowlist hosts.
# - bind-paths-unique: canonical BindPaths/BindReadOnlyPaths destinations are
#   unique per unit across both options, and confinement.enable units do not
#   manually bind /nix/store or /bin/sh in serviceConfig (handled by drop-in).
#   Assumes NixOS module lists do not rely on systemd's empty-string reset
#   semantics (`BindPaths = [ "/a" "" "/a" ]`).
{
  self,
  lib,
  addresses,
  contract,
  contractIssues,
  ...
}:
let
  hardening = import ../../../modules/hardening.nix;
  inherit (hardening) baseline;
  baselineKeys = lib.attrNames baseline;
  registryHosts = lib.attrNames addresses.hosts;
  inventoriedHosts = lib.attrNames hardening.units;
  allHosts = lib.attrNames self.nixosConfigurations;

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

  baselineUnitIssues =
    cfg: unit: spec:
    if !builtins.hasAttr unit cfg.systemd.services then
      [ "${unit}: inventoried but not defined on this host" ]
    else if spec ? exempt then
      [ ]
    else
      let
        svc = cfg.systemd.services.${unit};
        sc = svc.serviceConfig;
        minus = spec.minus or [ ];
        unknown = lib.filter (k: !builtins.hasAttr k baseline) minus;
        stale = lib.filter (k: builtins.hasAttr k baseline && satisfies sc k) minus;
        violated = lib.filter (k: !satisfies sc k) (lib.subtractLists minus baselineKeys);
        hasConfine = spec ? confine && builtins.isBool spec.confine;
        actualConfine = svc.confinement.enable or false;
      in
      lib.optional (unknown != [ ]) "${unit}: unknown minus keys ${toString unknown}"
      ++ lib.optional (stale != [ ]) "${unit}: minus keys already satisfy baseline ${toString stale}"
      ++ lib.optional (violated != [ ]) "${unit}: missing or weakened baseline keys ${toString violated}"
      ++ lib.optional (!hasConfine) "${unit}: missing boolean confine disposition"
      ++
        lib.optional (hasConfine && actualConfine != spec.confine)
          "${unit}: confinement.enable=${lib.boolToString actualConfine} != inventory confine=${lib.boolToString spec.confine}"
      ++ lib.optional (
        hasConfine && !spec.confine && (spec.confineWhy or "") == ""
      ) "${unit}: confine=false requires non-empty confineWhy";

  excludedPrefixes = [
    "systemd-"
    "podman-"
    "docker-"
    "nix-"
    "acme-"
  ];

  triggeredBy =
    timers:
    lib.mapAttrsToList
      (name: timer: lib.removeSuffix ".service" (toString (timer.timerConfig.Unit or "${name}.service")))
      (
        lib.filterAttrs (
          _: timer:
          (timer.enable or true)
          && (
            (timer.wantedBy or [ ]) != [ ] || (timer.requiredBy or [ ]) != [ ] || (timer.upheldBy or [ ]) != [ ]
          )
        ) timers
      );

  targetNames =
    cfg:
    let
      triggered = triggeredBy cfg.systemd.timers;
    in
    lib.filter (
      name:
      let
        svc = cfg.systemd.services.${name};
        typ = svc.serviceConfig.Type or null;
      in
      (svc.enable or true)
      && !lib.hasInfix "@" name
      && !lib.any (prefix: lib.hasPrefix prefix name) excludedPrefixes
      && typ != "oneshot"
      && typ != "dbus"
      && (
        (svc.wantedBy or [ ]) != [ ]
        || (svc.requiredBy or [ ]) != [ ]
        || (svc.upheldBy or [ ]) != [ ]
        || lib.elem name triggered
      )
    ) (lib.attrNames cfg.systemd.services);

  completenessIssuesFor =
    cfg: host: allowlist:
    let
      targets = targetNames cfg;
      inventoried = lib.attrNames hardening.units.${host};
      allowed = lib.attrNames allowlist;
      uncovered = lib.subtractLists inventoried targets;
      missing = lib.subtractLists allowed uncovered;
      stale = lib.filter (name: !lib.elem name uncovered) allowed;
      blank = lib.filter (name: allowlist.${name} == "") allowed;
    in
    lib.optional (missing != [ ]) "missing from inventory and allowlist: ${toString missing}"
    ++ lib.optional (stale != [ ]) "stale allowlist rows: ${toString stale}"
    ++ lib.optional (blank != [ ]) "allowlist rows with an empty reason: ${toString blank}";

  stripFlags =
    s:
    if s == "" || !(lib.hasPrefix "-" s || lib.hasPrefix "+" s) then
      s
    else
      stripFlags (lib.substring 1 (builtins.stringLength s - 1) s);

  trimSlash =
    p:
    if p == "/" || !lib.hasSuffix "/" p then
      p
    else
      trimSlash (lib.substring 0 (builtins.stringLength p - 1) p);

  canonBindDest =
    entry:
    let
      stripped = stripFlags entry;
      parts = lib.splitString ":" stripped;
      dst =
        if builtins.length parts >= 2 && builtins.elemAt parts 1 != "" then
          builtins.elemAt parts 1
        else
          builtins.elemAt parts 0;
    in
    # builtins.split copies the source path's store context onto every piece.
    # groupBy uses the destination as an attribute name, which rejects a
    # context the destination text does not contain (ca-bundle:/etc/ssl/...).
    builtins.unsafeDiscardStringContext (trimSlash dst);

  bindTokens =
    value:
    if value == null then
      [ ]
    else
      lib.filter (t: t != "") (
        lib.concatMap (
          piece: lib.splitString " " (builtins.replaceStrings [ "\n" "\t" ] [ " " " " ] piece)
        ) (map toString (lib.toList value))
      );

  bindUnitIssues =
    name: svc:
    let
      sc = svc.serviceConfig or { };
      dests = lib.filter (p: p != "") (
        map canonBindDest (bindTokens (sc.BindPaths or null) ++ bindTokens (sc.BindReadOnlyPaths or null))
      );
      dups = lib.filterAttrs (_: ps: builtins.length ps > 1) (lib.groupBy (p: p) dests);
      confined = svc.confinement.enable or false;
      forbidden = lib.optionals confined (
        lib.filter (p: p == "/bin/sh" || p == "/nix/store" || lib.hasPrefix "/nix/store/" p) dests
      );
    in
    lib.optionals (dups != { }) [
      "${name}: duplicate bind destination ${toString (lib.attrNames dups)}"
    ]
    ++ lib.optionals (forbidden != [ ]) [
      "${name}: confinement unit binds ${toString forbidden} in serviceConfig"
    ];

  # Single lightweight extendModules probe on yirukou (no HM/Stylix) proving
  # both contracts catch synthetic regressions and accept benign controls.
  probeCfg =
    (self.nixosConfigurations.yirukou.extendModules {
      modules = [
        {
          systemd = {
            timers.synthetic-timer = {
              wantedBy = [ "timers.target" ];
              timerConfig.OnCalendar = "daily";
            };
            services = {
              synthetic-uninventoried = {
                wantedBy = [ "multi-user.target" ];
                serviceConfig.ExecStart = "true";
              };
              synthetic-timer.serviceConfig.ExecStart = "true";
              synthetic-bind-dup.serviceConfig = {
                BindPaths = [
                  "/tmp/dup"
                  "/tmp/dup/"
                  "/var/lib/elsewhere:/tmp/cross"
                ];
                BindReadOnlyPaths = [ "-/tmp/cross" ];
              };
              synthetic-bind-string.serviceConfig.BindPaths = "/var/lib/acme/.minica:/tmp/ca /tmp/ca";
              synthetic-bind-empty-dst.serviceConfig.BindPaths = [
                "/tmp/empty-dst::rbind"
                "/tmp/empty-dst"
              ];
              synthetic-store-bind = {
                confinement.enable = true;
                serviceConfig.BindReadOnlyPaths = [
                  "/nix/store/deadbeef-manual"
                  "+/bin/sh"
                ];
              };
              synthetic-benign = {
                confinement.enable = true;
                serviceConfig = {
                  BindPaths = [ "/tmp/benign-rw" ];
                  BindReadOnlyPaths = [
                    "/nix/store-extra"
                    "/nix/store/deadbeef-ca:/etc/ssl/certs/ca-certificates.crt"
                  ];
                };
              };
            };
          };
        }
      ];
    }).config;

  staleProbe = completenessIssuesFor self.nixosConfigurations.yirukou.config "yirukou" (
    (hardening.upstreamAllowlist.yirukou or { })
    // {
      synthetic-stale = "not a target";
    }
  );

  completenessProbe = completenessIssuesFor probeCfg "yirukou" (
    hardening.upstreamAllowlist.yirukou or { }
  );

  bindProbe = lib.concatLists (lib.mapAttrsToList bindUnitIssues probeCfg.systemd.services);

  unknownAllowlistHosts = lib.subtractLists inventoriedHosts (
    lib.attrNames hardening.upstreamAllowlist
  );
in
{
  baseline = lib.map (
    host:
    contractIssues "hardening-baseline" host (
      lib.concatLists (
        lib.mapAttrsToList (baselineUnitIssues
          self.nixosConfigurations.${host}.config
        ) hardening.units.${host}
      )
    )
  ) inventoriedHosts;

  completeness =
    lib.map (
      host:
      contractIssues "hardening-completeness" host (
        completenessIssuesFor self.nixosConfigurations.${host}.config host (
          hardening.upstreamAllowlist.${host} or { }
        )
      )
    ) inventoriedHosts
    ++ [
      (contract "hardening-completeness" "registry-hosts" (
        inventoriedHosts == registryHosts
      ) "hardening.units hosts ${toString inventoriedHosts} != registry hosts ${toString registryHosts}")
      (contract "hardening-completeness" "allowlist-hosts" (
        unknownAllowlistHosts == [ ]
      ) "upstreamAllowlist has hosts outside hardening.units: ${toString unknownAllowlistHosts}")
      (contract "hardening-completeness" "synthetic-stale"
        (lib.any (lib.hasInfix "synthetic-stale") staleProbe)
        "stale allowlist row was accepted"
      )
      (contract "hardening-completeness" "synthetic-uninventoried" (
        lib.any (lib.hasInfix "synthetic-uninventoried") completenessProbe
        && lib.any (lib.hasInfix "synthetic-timer") completenessProbe
      ) "uninventoried wantedBy or timer unit was accepted: ${toString completenessProbe}")
    ];

  bindPathsUnique =
    lib.map (
      host:
      contractIssues "bind-paths-unique" host (
        lib.concatLists (
          lib.mapAttrsToList bindUnitIssues self.nixosConfigurations.${host}.config.systemd.services
        )
      )
    ) allHosts
    ++ [
      (contract "bind-paths-unique" "synthetic-probe" (
        lib.any (lib.hasInfix "/tmp/dup") bindProbe
        && lib.any (lib.hasInfix "/tmp/cross") bindProbe
        && lib.any (lib.hasInfix "/tmp/ca") bindProbe
        && lib.any (lib.hasInfix "/tmp/empty-dst") bindProbe
        && lib.any (lib.hasInfix "/nix/store/deadbeef-manual") bindProbe
        && lib.any (lib.hasInfix "/bin/sh") bindProbe
        && !lib.any (lib.hasInfix "synthetic-benign") bindProbe
      ) "bind-paths-unique probe failed: ${toString bindProbe}")
    ];
}
