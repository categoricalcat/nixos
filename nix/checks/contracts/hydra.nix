# Hydra CI and isolated Harmonia cache contracts (Phase 3.1):
# - Active gang ingress: hydra.aset.love (Authelia-gated + /ws live logs) and
#   nix-cache.aset.love (restricted read-only cache) come from the registry,
#   and `hydra` stays out of `postgresql.ensureDatabases` (hydra-init owns DB).
# - Enabled extendModules probes on yifuwuqi, yitaishi, and yixiaoqing verify
#   unit inventory, listeners, Tailscale single-peer firewall rule, resource
#   limits, backup timer, token trust, isolated Harmonia DB, and client trust
#   before live rollout flips the host switches.
{
  self,
  lib,
  addresses,
  contractIssues,
  ...
}:
let
  yifuwuqiHost = addresses.hosts.yifuwuqi;
  yitaishiHost = addresses.hosts.yitaishi;
  inherit (yifuwuqiHost.services) hydra nix-cache;
  tsIp = yifuwuqiHost.network.tailscale.ipv4.host;

  # Hydra's 10% free-space default can silently disable a builder on a ~1 TB
  # root while yifuwuqi's queue-runner 20 GiB floor is still safe. Pin the
  # chosen 5% builder policy so the default cannot creep back in.
  maxBuilderDiskThreshold = 5.0;
  hasSafeDiskThresholds =
    settings:
    let
      store = settings.storeAvailThreshold or 10.0;
      buildDir = settings.buildDirAvailThreshold or 10.0;
    in
    store > 0.0
    && store <= maxBuilderDiskThreshold
    && buildDir > 0.0
    && buildDir <= maxBuilderDiskThreshold;

  yifuwuqiLive = self.nixosConfigurations.yifuwuqi.config;
  yirukouLive = self.nixosConfigurations.yirukou.config;

  yifuwuqiEnabled =
    (self.nixosConfigurations.yifuwuqi.extendModules {
      modules = [
        {
          yi.services = {
            hydra = {
              enable = true;
              ciTrigger.enable = true;
            };
            nixCache.enable = true;
          };
        }
      ];
    }).config;

  yitaishiEnabled =
    (self.nixosConfigurations.yitaishi.extendModules {
      modules = [
        {
          yi.services.hydra.builder.enable = true;
        }
      ];
    }).config;

  testPubKey = "nix-cache.aset.love-1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
  yixiaoqingEnabled =
    (self.nixosConfigurations.yixiaoqing.extendModules {
      modules = [
        {
          yi.services.nixCache.client = {
            enable = true;
            publicKey = testPubKey;
          };
        }
      ];
    }).config;

  ingressIssues =
    let
      edgeHydra = yirukouLive.services.nginx.virtualHosts.${hydra.domain} or null;
      edgeCache = yirukouLive.services.nginx.virtualHosts.${nix-cache.domain} or null;
      localHydra = yifuwuqiLive.services.nginx.virtualHosts.${hydra.domain} or null;
      localCache = yifuwuqiLive.services.nginx.virtualHosts.${nix-cache.domain} or null;
    in
    lib.optional (edgeHydra == null) "yirukou missing ${hydra.domain} vhost"
    ++ lib.optional (edgeCache == null) "yirukou missing ${nix-cache.domain} vhost"
    ++ lib.optional (
      edgeHydra != null && !(edgeHydra.locations."/".proxyWebsockets or false)
    ) "yirukou ${hydra.domain} must proxy WebSockets for live logs"
    ++ lib.optional (
      localHydra == null
      || (localHydra.locations."/".proxyPass or null) != "http://127.0.0.1:${toString hydra.port}"
    ) "yifuwuqi ${hydra.domain}/ must proxy to loopback hydra-server:${toString hydra.port}"
    ++ lib.optional (
      localHydra == null
      || (localHydra.locations."/ws".proxyPass or null) != "http://127.0.0.1:${toString hydra.wsPort}"
      || !(localHydra.locations."/ws".proxyWebsockets or false)
    ) "yifuwuqi ${hydra.domain}/ws must proxy WebSockets to loopback hydra-ws:${toString hydra.wsPort}"
    ++ lib.optional (
      localCache == null
      || (localCache.locations."/".proxyPass or null) != "http://127.0.0.1:${toString nix-cache.port}"
    ) "yifuwuqi ${nix-cache.domain}/ must proxy to loopback harmonia:${toString nix-cache.port}"
    ++ lib.optional (lib.elem "hydra" yifuwuqiLive.services.postgresql.ensureDatabases) "hydra DB must be created only by hydra-init, not postgresql.ensureDatabases";

  coordinatorIssues =
    let
      c = yifuwuqiEnabled;
      h = c.services.hydra;
      b = c.services.hydra-builder;
      hc = c.services.harmonia.cache;
      fw = c.networking.firewall;
      expectedUnits = [
        "hydra-server"
        "hydra-evaluator"
        "hydra-queue-runner"
        "hydra-notify"
        "hydra-send-stats"
        "hydra-ws"
        "hydra-builder"
        "hydra-bootstrap-admin"
        "hydra-sync-jobsets"
        "hydra-cache-init"
        "hydra-cache-sync"
        "harmonia"
      ];
      missingUnits = lib.filter (
        u: !(c.systemd.services ? ${u}) || !(c.systemd.services.${u}.enable or true)
      ) expectedUnits;
      scrapeJobs = map (j: j.job_name) c.services.prometheus.scrapeConfigs;
    in
    lib.optional (missingUnits != [ ]) "missing/disabled units: ${toString missingUnits}"
    ++ lib.optional h.adHoc.enable "hydra-ad-hoc must stay disabled"
    ++ lib.optional (
      h.listenHost != "127.0.0.1" || h.port != hydra.port
    ) "hydra-server must bind 127.0.0.1:${toString hydra.port}"
    ++ lib.optional (
      h.queueRunner.grpc.address != tsIp || h.queueRunner.grpc.port != hydra.grpcPort
    ) "hydra-queue-runner gRPC must bind ${tsIp}:${toString hydra.grpcPort}"
    ++ lib.optional (
      !(c.systemd.sockets.hydra-queue-runner-grpc.socketConfig.FreeBind or false)
    ) "hydra-queue-runner-grpc socket must set FreeBind = true"
    ++ lib.optional (
      h.queueRunner.rest.address != "127.0.0.1" || h.queueRunner.rest.port != hydra.restPort
    ) "hydra-queue-runner REST must bind 127.0.0.1:${toString hydra.restPort}"
    ++ lib.optional (
      h.ws.bind.address != "127.0.0.1" || h.ws.bind.port != hydra.wsPort
    ) "hydra-ws must bind 127.0.0.1:${toString hydra.wsPort}"
    ++ lib.optional (
      !lib.elem "hydra-init.service" (c.systemd.services.hydra-ws.requires or [ ])
    ) "hydra-ws must require hydra-init.service for PostgreSQL restart recovery"
    ++ lib.optional (
      (h.evaluatorSettings.max_concurrent_evals or null) != 1
    ) "hydra-evaluator max_concurrent_evals must be 1"
    ++
      lib.optional
        (
          (
            (h.evaluatorSettings.evaluator_workers or 1)
            * (h.evaluatorSettings.evaluator_max_memory_size or 4096)
          ) < 8192
        )
        "hydra-evaluator memory budget (evaluator_workers * evaluator_max_memory_size) must be >= 8192 MiB for full gang eval"
    ++ lib.optional (
      (c.systemd.services.hydra-evaluator.serviceConfig.MemoryMax or null) != "12G"
    ) "hydra-evaluator must set MemoryMax"
    ++ lib.optional (
      (c.systemd.slices.system-hydra.sliceConfig.CPUWeight or null) != 50
    ) "system-hydra.slice must cap CPUWeight to 50"
    ++ lib.optional (lib.elem "hydra" c.services.postgresql.ensureDatabases) "hydra must not be added to postgresql.ensureDatabases"
    ++ lib.optional (
      !lib.elem "hydra" c.services.postgresqlBackup.databases
    ) "hydra must be backed up by postgresqlBackup"
    ++ lib.optional (
      (h.queueRunner.settings.tokenPaths or [ ]) == [ ]
    ) "hydra-queue-runner must authenticate builders with tokenPaths"
    ++ lib.optional (b.authorizationFile == null) "local hydra-builder must set authorizationFile"
    ++ lib.optional (
      !hasSafeDiskThresholds b.settings
    ) "local hydra-builder must set storeAvailThreshold and buildDirAvailThreshold at or below 5%"
    ++ lib.optional (
      lib.elem hydra.grpcPort (fw.allowedTCPPorts or [ ])
      || lib.elem hydra.grpcPort ((fw.interfaces.eno1 or { }).allowedTCPPorts or [ ])
      || lib.elem hydra.grpcPort ((fw.interfaces.tailscale0 or { }).allowedTCPPorts or [ ])
    ) "hydra gRPC port ${toString hydra.grpcPort} must not be opened globally or interface-wide"
    ++ lib.optional (
      !(
        lib.hasInfix yitaishiHost.network.tailscale.ipv4.host fw.extraInputRules
        && lib.hasInfix (toString hydra.grpcPort) fw.extraInputRules
      )
    ) "yifuwuqi firewall must admit only yitaishi on hydra gRPC port ${toString hydra.grpcPort}"
    ++ lib.optional (
      (hc.settings.bind or null) != "127.0.0.1:${toString nix-cache.port}"
    ) "harmonia must bind 127.0.0.1:${toString nix-cache.port}"
    ++ lib.optional (
      (hc.settings.nix_db_path or null) != "/var/lib/nix-cache/db.sqlite"
    ) "harmonia must read isolated /var/lib/nix-cache/db.sqlite, never host db.sqlite"
    ++ lib.optional ((hc.signKeyPaths or [ ]) == [ ]) "harmonia must configure signKeyPaths"
    ++ lib.optional (
      !lib.elem "hydra-cache-init.service" (c.systemd.services.harmonia.requires or [ ])
    ) "harmonia must require hydra-cache-init.service so db.sqlite exists on cold boot"
    ++ lib.optional (
      c.systemd.services ? hydra-status-report
    ) "hydra-status-report must not exist; Forgejo Actions owns commit status"
    ++
      lib.optional
        (
          (c.sops.templates."hydra-webhook.conf".group or null) != "hydra"
          || (c.sops.templates."hydra-webhook.conf".mode or null) != "0440"
        )
        "hydra-webhook.conf template must be 0440 group hydra so hydra-notify and hydra-send-stats can parse hydra.conf"
    ++ lib.optional (lib.hasInfix "%" (
      lib.replaceStrings [ "%%" ] [ "" ] (
        c.systemd.services.hydra-bootstrap-admin.environment.HYDRA_DATABASE_URL or ""
      )
    )) "hydra-bootstrap-admin HYDRA_DATABASE_URL must double-escape % for systemd Environment="
    ++
      lib.optional
        (
          (c.systemd.timers.hydra-cache-sync.timerConfig.OnActiveSec or null) == null
          || (c.systemd.timers.hydra-cache-sync.timerConfig ? OnBootSec)
        )
        "hydra-cache-sync.timer must use OnActiveSec (not OnBootSec) so live switch does not race hydra-server startup"
    ++
      lib.optional
        (
          (c.sops.secrets."tokens/hydra-trigger-password".owner or null) != "nix-builder"
          || (c.sops.secrets."tokens/hydra-trigger-password".mode or null) != "0400"
          || !lib.hasInfix "--wipe-roles --role eval-jobset" (
            c.systemd.services.hydra-bootstrap-admin.script or ""
          )
        )
        "ciTrigger must provision 0400 nix-builder trigger password and scope forgejo-trigger strictly to eval-jobset"
    ++ lib.optional (
      !lib.all (j: lib.elem j scrapeJobs) [
        "hydra-queue-runner"
        "hydra-notify"
        "nix-cache"
      ]
    ) "prometheus missing Hydra/Harmonia scrape jobs when enabled";

  builderIssues =
    let
      b = yitaishiEnabled.services.hydra-builder;
    in
    lib.optional (!b.enable) "hydra-builder must be enabled on yitaishi probe"
    ++ lib.optional (
      b.queueRunnerAddr != "http://${tsIp}:${toString hydra.grpcPort}"
    ) "yitaishi hydra-builder must target ${tsIp}:${toString hydra.grpcPort}"
    ++ lib.optional (b.authorizationFile == null) "yitaishi hydra-builder must set authorizationFile"
    ++ lib.optional (
      !hasSafeDiskThresholds b.settings
    ) "yitaishi hydra-builder must set storeAvailThreshold and buildDirAvailThreshold at or below 5%"
    ++ lib.optional (
      (b.settings.speedFactor or 0) <= yifuwuqiHost.nixBuild.speedFactor
    ) "yitaishi builder speedFactor must exceed yifuwuqi's so remote builds are preferred"
    ++ lib.optional (
      !lib.elem "kvm" (b.settings.supportedFeatures or [ ])
    ) "yitaishi builder must advertise kvm";

  clientTrustIssues =
    let
      livePubKey = lib.strings.trim (builtins.readFile ../../../secrets/keys/nix-cache.pub);
      s = yixiaoqingEnabled.nix.settings;
      liveMissing = lib.concatMap (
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
    in
    lib.optional (
      !lib.elem "https://${nix-cache.domain}" s.substituters
    ) "nix-cache client must add https://${nix-cache.domain} substituter"
    ++ lib.optional (
      !lib.elem testPubKey s.trusted-public-keys
    ) "nix-cache client must add trusted public key"
    ++ liveMissing;

  # Phase 4.3: preserve Forgejo audits (`flake-checker`, `trivy`), Git-free
  # sandbox verification (`nix-fast-build`, `drop-to-none`, `sandbox-egress`),
  # `hydra-bridge` on runner PATH, and zero trusted ad-hoc daemon exposure.
  maintenanceIssues =
    let
      runnerPkgs = map lib.getName yifuwuqiLive.services.forgejo-runner.instances.yifuwuqi.hostPackages;
      requiredRunnerPkgs = [
        "flake-checker"
        "trivy"
        "nix-fast-build"
        "hydra-bridge"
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
      !lib.hasInfix "flake-checker" ciYml || !lib.hasInfix "trivy fs" ciYml
    ) ".forgejo/workflows/ci.yml must retain flake-checker and trivy audit job"
    ++
      lib.optional
        (
          !lib.hasInfix "git archive HEAD" autoMaintSh
          || !lib.hasInfix "nix-fast-build" autoMaintSh
          || !lib.hasInfix "protected_paths" autoMaintSh
        )
        "ci/auto-maintenance.sh must retain Git-free archive, nix-fast-build sandbox verify, and protected_paths guard";
in
[
  (contractIssues "hydra-ingress" "gang" ingressIssues)
  (contractIssues "hydra-coordinator" "yifuwuqi" coordinatorIssues)
  (contractIssues "hydra-builder" "yitaishi" builderIssues)
  (contractIssues "nix-cache-client" "yixiaoqing" clientTrustIssues)
  (contractIssues "hydra-maintenance" "yifuwuqi" maintenanceIssues)
]
