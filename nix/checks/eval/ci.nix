# CI pipeline, distributed builds SSH ordering, and isolated Harmonia cache contracts:
# - Active gang ingress: nix-cache.aset.love comes from the registry; hydra.aset.love is absent.
# - yifuwuqi runs standalone Harmonia + nix-cache-init (zero hydra-* units), retains
#   keep-outputs/keep-derivations, allocates runner/nix-daemon OOM caps, and places
#   `Match User nix-builder Host yitaishi` BEFORE `Host *` so fast ConnectTimeout/KeepAlive apply.
# - Every host trusts the signed cache; runner preserves audit, sandbox, and ci-bridge packages.
{
  self,
  lib,
  addresses,
  contractIssues,
  lines,
  ...
}:
let
  yifuwuqiHost = addresses.hosts.yifuwuqi;
  inherit (yifuwuqiHost.services) nix-cache;
  yifuwuqiLive = self.nixosConfigurations.yifuwuqi.config;
  yitaishiLive = self.nixosConfigurations.yitaishi.config;
  yirukouLive = self.nixosConfigurations.yirukou.config;

  ingressIssues =
    let
      edgeCache = yirukouLive.services.nginx.virtualHosts.${nix-cache.domain} or null;
      localCache = yifuwuqiLive.services.nginx.virtualHosts.${nix-cache.domain} or null;
      hydraDomain = "hydra.${addresses.baseDomain}";
    in
    lib.optional (edgeCache == null) "yirukou missing ${nix-cache.domain} vhost"
    ++ lib.optional (
      localCache == null
      || (localCache.locations."/".proxyPass or null) != "http://127.0.0.1:${toString nix-cache.port}"
    ) "yifuwuqi ${nix-cache.domain}/ must proxy to loopback harmonia:${toString nix-cache.port}"
    ++ lib.optional (
      yirukouLive.services.nginx.virtualHosts ? ${hydraDomain}
    ) "yirukou still declares retired ${hydraDomain} vhost"
    ++ lib.optional (
      yifuwuqiLive.services.nginx.virtualHosts ? ${hydraDomain}
    ) "yifuwuqi still declares retired ${hydraDomain} vhost"
    ++ lib.optional (lib.elem "hydra" yifuwuqiLive.services.postgresql.ensureDatabases) "hydra must not be in postgresql.ensureDatabases";

  nixCacheIssues =
    let
      c = yifuwuqiLive;
      hc = c.services.harmonia.cache;
      expectedUnits = [
        "nix-cache-init"
        "harmonia"
      ];
      missingUnits = lib.filter (
        u: !(c.systemd.services ? ${u}) || !(c.systemd.services.${u}.enable or true)
      ) expectedUnits;
      hydraUnitsOn = cfg: lib.filter (lib.hasPrefix "hydra-") (lib.attrNames cfg.systemd.services);
      yifuwuqiHydra = hydraUnitsOn c;
      yitaishiHydra = hydraUnitsOn yitaishiLive;
      scrapeJobs = map (j: j.job_name) c.services.prometheus.scrapeConfigs;
      rules = c.systemd.tmpfiles.rules;
      hasRule = needle: lib.any (lib.hasInfix needle) rules;
    in
    lib.optional (missingUnits != [ ]) "missing/disabled units: ${toString missingUnits}"
    ++ lib.optional (yifuwuqiHydra != [ ]) "retired hydra units on yifuwuqi: ${toString yifuwuqiHydra}"
    ++ lib.optional (yitaishiHydra != [ ]) "retired hydra units on yitaishi: ${toString yitaishiHydra}"
    ++ lib.optional (
      !(c.nix.settings.keep-outputs or false)
    ) "yifuwuqi must set nix.settings.keep-outputs = true"
    ++ lib.optional (
      !(c.nix.settings.keep-derivations or false)
    ) "yifuwuqi must set nix.settings.keep-derivations = true"
    ++ lib.optional (
      (hc.settings.bind or null) != "127.0.0.1:${toString nix-cache.port}"
    ) "harmonia must bind 127.0.0.1:${toString nix-cache.port}"
    ++ lib.optional (
      (hc.settings.nix_db_path or null) != "/var/lib/nix-cache/db.sqlite"
    ) "harmonia must read isolated /var/lib/nix-cache/db.sqlite, never host db.sqlite"
    ++ lib.optional ((hc.signKeyPaths or [ ]) == [ ]) "harmonia must configure signKeyPaths"
    ++ lib.optional (
      !lib.elem "nix-cache-init.service" (c.systemd.services.harmonia.requires or [ ])
    ) "harmonia must require nix-cache-init.service so db.sqlite exists on cold boot"
    ++ lib.optional (
      !hasRule "d /var/lib/nix-cache 0755 nix-builder nix-builder"
      || !hasRule "Z /var/lib/nix-cache - nix-builder nix-builder"
      || !hasRule "d /nix/var/nix/gcroots/nix-cache 0755 nix-builder nix-builder"
      || !hasRule "d /nix/var/nix/gcroots/ci-runs 0755 nix-builder nix-builder"
    ) "tmpfiles missing nix-builder ownership rules for /var/lib/nix-cache or gcroots"
    ++ lib.optional (!lib.elem "nix-cache" scrapeJobs) "prometheus missing nix-cache scrape job"
    ++ lib.optional (lib.any (
      j: lib.hasPrefix "hydra-" j
    ) scrapeJobs) "prometheus still scrapes retired hydra jobs"
    ++ lib.optional (
      (c.systemd.services.forgejo-runner-yifuwuqi.serviceConfig.MemoryMax or null) != "11G"
      || (c.systemd.services.nix-daemon.serviceConfig.MemoryMax or null) != "10G"
    ) "yifuwuqi oom caps must give forgejo-runner-yifuwuqi MemoryMax=11G and nix-daemon MemoryMax=10G";

  distributedBuildsSshIssues =
    let
      c = yifuwuqiLive;
      sshLines = lines c.programs.ssh.extraConfig;
      indexOf =
        needle:
        (lib.foldl'
          (
            acc: l:
            if acc.found != null then
              acc
            else if l == needle then
              acc // { found = acc.idx; }
            else
              acc // { idx = acc.idx + 1; }
          )
          {
            idx = 0;
            found = null;
          }
          sshLines
        ).found;
      matchIdx = indexOf "Match User nix-builder Host yitaishi";
      hostStarIdx = indexOf "Host *";
      matchBlock =
        (lib.foldl'
          (
            acc: l:
            if acc.state == "done" then
              acc
            else if acc.state == "in" then
              if lib.hasPrefix "Match " l || lib.hasPrefix "Host " l then
                acc // { state = "done"; }
              else
                acc // { result = acc.result ++ [ l ]; }
            else if l == "Match User nix-builder Host yitaishi" then
              {
                state = "in";
                result = [ l ];
              }
            else
              acc
          )
          {
            state = "before";
            result = [ ];
          }
          sshLines
        ).result;
      requiredDirectives = [
        "ConnectTimeout 3"
        "ConnectionAttempts 1"
        "ServerAliveInterval 15"
        "ServerAliveCountMax 2"
        "BatchMode yes"
        "RequestTTY no"
        "IdentityFile /persist/keys/ssh/ssh_host_mldsa44_ed25519_key"
      ];
      missingDirectives = lib.filter (d: !lib.elem d matchBlock) requiredDirectives;
      yitaishiMachine = lib.findFirst (m: m.hostName == "yitaishi") null c.nix.buildMachines;
      yifuwuqiMachine = lib.findFirst (m: m.hostName == "yifuwuqi") null yitaishiLive.nix.buildMachines;
    in
    lib.optional (!c.nix.distributedBuilds) "yifuwuqi must enable nix.distributedBuilds"
    ++ lib.optional (
      yitaishiMachine == null
      || yitaishiMachine.sshUser != "nix-builder"
      || yitaishiMachine.protocol != "ssh-ng"
      || yitaishiMachine.speedFactor <= yifuwuqiHost.nixBuild.speedFactor
    ) "yifuwuqi buildMachines must prefer ssh-ng://nix-builder@yitaishi"
    ++ lib.optional (
      yitaishiMachine == null || yitaishiMachine.mandatoryFeatures != [ "big-parallel" ]
    ) "yifuwuqi may send only big-parallel builds to yitaishi"
    ++ lib.optional (
      !yitaishiLive.nix.distributedBuilds
      || yifuwuqiMachine == null
      || yifuwuqiMachine.maxJobs != 2
      || yifuwuqiMachine.mandatoryFeatures != [ ]
      || lib.elem "big-parallel" yifuwuqiMachine.supportedFeatures
    ) "yitaishi must allow two concurrent jobs on yifuwuqi and exclude big-parallel builds"
    ++ lib.optional (
      matchIdx == null
    ) "yifuwuqi ssh config missing `Match User nix-builder Host yitaishi`"
    ++ lib.optional (
      matchIdx != null && hostStarIdx != null && matchIdx > hostStarIdx
    ) "`Match User nix-builder Host yitaishi` must precede `Host *` so fast timeouts win"
    ++ lib.optional (
      missingDirectives != [ ]
    ) "`Match User nix-builder Host yitaishi` missing directives: ${toString missingDirectives}"
    ++ lib.optional (lib.elem "User nix-builder" sshLines) "bare `User nix-builder` leaks into interactive ssh; scope via `Match User nix-builder Host ...`";

  clientTrustIssues =
    let
      livePubKey = lib.strings.trim (builtins.readFile ../../../secrets/keys/nix-cache.pub);
    in
    lib.concatMap (
      host:
      let
        hs = self.nixosConfigurations.${host}.config.nix.settings;
      in
      lib.optional (
        !lib.elem "https://${nix-cache.domain}" hs.substituters
      ) "${host} missing https://${nix-cache.domain} substituter"
      ++ lib.optional (
        !lib.elem livePubKey hs.trusted-public-keys
      ) "${host} missing live nix-cache public key"
    ) (builtins.attrNames self.nixosConfigurations);

  maintenanceIssues =
    let
      runnerPkgs = map lib.getName yifuwuqiLive.services.forgejo-runner.instances.yifuwuqi.hostPackages;
      requiredRunnerPkgs = [
        "flake-checker"
        "gnutar"
        "trivy"
        "nix-eval-jobs"
        "nix-fast-build"
        "ci-bridge"
        "util-linux"
      ];
      missingPkgs = lib.filter (p: !lib.elem p runnerPkgs) requiredRunnerPkgs;
      ciYml = builtins.readFile ../../../.forgejo/workflows/ci.yml;
      autoMaintSh = builtins.readFile ../../../ci/auto-maintenance.sh;
    in
    lib.optional (missingPkgs != [ ]) "yifuwuqi runner missing hostPackages: ${toString missingPkgs}"
    ++ lib.optional (
      !(yifuwuqiLive.security.wrappers ? drop-to-none)
    ) "yifuwuqi missing drop-to-none sandbox privilege wrapper"
    ++ lib.optional (
      !(yifuwuqiLive.networking.nftables.tables ? sandbox-egress)
    ) "yifuwuqi missing sandbox-egress nftables confinement table"
    ++ lib.optional (
      !lib.hasInfix "flake-checker" ciYml
      || !lib.hasInfix "trivy fs" ciYml
      || !lib.hasInfix "ci-bridge eval" ciYml
      || !lib.hasInfix "ci-bridge build" ciYml
      || !lib.hasInfix "ci-bridge publish" ciYml
      || !lib.hasInfix "name: PR Check" ciYml
    ) ".forgejo/workflows/ci.yml missing required audit/eval/build/publish/PR Check stages"
    ++
      lib.optional
        (
          !lib.hasInfix "git archive HEAD" autoMaintSh
          || !lib.hasInfix "nix-fast-build" autoMaintSh
          || !lib.hasInfix "protected_paths" autoMaintSh
          || !lib.hasInfix "flock -x" autoMaintSh
        )
        "ci/auto-maintenance.sh must retain Git-free archive, nix-fast-build sandbox verify, flock eval.lock, and protected_paths guard";
in
[
  (contractIssues "ci-ingress" "gang" ingressIssues)
  (contractIssues "nix-cache" "yifuwuqi" nixCacheIssues)
  (contractIssues "distributed-builds-ssh" "yifuwuqi" distributedBuildsSshIssues)
  (contractIssues "nix-cache-client" "gang" clientTrustIssues)
  (contractIssues "ci-maintenance" "yifuwuqi" maintenanceIssues)
]
