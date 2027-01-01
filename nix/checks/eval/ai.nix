{
  self,
  lib,
  addresses,
  contractIssues,
  ...
}:
# Only yifuwuqi orchestrates AI agents (opencode and dsh). Client hosts, edge
# hosts, and standalone homeConfigurations.yijia carry no opencode/dsh
# daemons, CLI packages, Home Manager files, or agent secrets; yifuwuqi keeps
# the units, which run as yi, and their credentials.
let
  inherit (addresses.hosts.yifuwuqi) services;
  passwordRegistry = import ../../../secrets/passwords.nix;
  # Every registered consumer instance must find its credential in the sops
  # manifest; the registry is the only place the mapping is written down.
  generatedSecrets = lib.mapAttrsToList (
    _name: spec: "passwords/${spec.key}"
  ) passwordRegistry.generated;
  agentFiles = {
    opencode = [
      ".config/opencode"
      ".opencode/skills"
    ];
    dsh = [
      ".dsh/AGENTS.md"
      ".dsh/cordis.patch.yml"
    ];
  };
  leakedAgentPkgs =
    pkgsList:
    lib.filter (
      n:
      lib.elem n [
        "opencode"
        "deepseek-harness"
      ]
    ) (map lib.getName pkgsList);
  hmAgentFiles =
    hm:
    lib.concatMap (
      f:
      lib.optional (
        f.enable && builtins.match "^(\\.config/opencode|\\.opencode|\\.dsh)(/.*)?$" f.target != null
      ) f.target
    ) (lib.attrValues hm.home.file);
  hmNonOrchestratorIssues =
    user: hm:
    let
      leakedPkgs = leakedAgentPkgs hm.home.packages;
      files = hmAgentFiles hm;
    in
    lib.optional (hm.programs.opencode.enable or false) "${user} programs.opencode.enable must be false"
    ++ lib.optional (
      leakedPkgs != [ ]
    ) "${user} home.packages carries agent packages: ${toString leakedPkgs}"
    ++ lib.optional (files != [ ]) "${user} home.file carries opencode/dsh files: ${toString files}";
in
lib.map (
  host:
  let
    cfg = self.nixosConfigurations.${host}.config;
    opencodeSvc = cfg.services.opencode.enable or false;
    dshSvc = cfg.services.dsh.enable or false;
    hmYi = lib.attrByPath [ "home-manager" "users" "yi" ] null cfg;
    hasDeepseekSecret = cfg.sops.secrets ? "tokens/deepseek";
    issues =
      if host == "yifuwuqi" then
        let
          files = if hmYi == null then [ ] else hmAgentFiles hmYi;
          deepseekSecret = cfg.sops.secrets."tokens/deepseek";
        in
        lib.optional (!opencodeSvc) "services.opencode.enable must be true"
        ++ lib.optional (!dshSvc) "services.dsh.enable must be true"
        ++ lib.optional (
          hmYi == null || !(hmYi.programs.opencode.enable or false)
        ) "yi programs.opencode.enable must be true"
        ++ lib.optional (
          hmYi == null || !lib.any (p: lib.getName p == "deepseek-harness") hmYi.home.packages
        ) "yi home.packages missing deepseek-harness"
        ++ lib.optional (
          !lib.all (f: lib.elem f files) [
            ".config/opencode/AGENTS.md"
            ".config/opencode/opencode.json"
            ".dsh/AGENTS.md"
            ".dsh/cordis.patch.yml"
          ]
        ) "yi home.file missing expected opencode/dsh configs (${toString files})"
        ++ lib.optional (!hasDeepseekSecret) "sops.secrets.\"tokens/deepseek\" missing"
        ++ lib.optional (
          hasDeepseekSecret
          && (deepseekSecret.owner != "yi" || deepseekSecret.group != "yi" || deepseekSecret.mode != "0400")
        ) "sops.secrets.\"tokens/deepseek\" must be 0400 yi:yi"
        ++ lib.concatMap (
          secret: lib.optional (!(cfg.sops.secrets ? ${secret})) "backend credential missing: ${secret}"
        ) generatedSecrets
        ++ lib.concatLists (
          lib.mapAttrsToList (
            unit: files:
            let
              inherit (services.${unit}) domain port;
              service = cfg.systemd.services.${unit};
              sc = service.serviceConfig;
              account = cfg.users.users.yi;
              inherit (account) home;
              path = lib.splitString ":" service.environment.PATH;
              location = cfg.services.nginx.virtualHosts.${domain}.locations."/";
            in
            lib.optional (
              !lib.elem "/run/current-system/sw/bin" path || !lib.elem "${hmYi.home.path}/bin" path
            ) "${unit} missing managed tools"
            ++ lib.optional (
              !account.isNormalUser
              || sc.User != "yi"
              || sc.Group != account.group
              || sc.WorkingDirectory != home
              || service.environment.HOME != home
              || sc.ProtectHome != "tmpfs"
              || !lib.elem home sc.BindPaths
              || !lib.elem "-${home}/.ssh" sc.InaccessiblePaths
              || sc.RemoveIPC
              || !sc.NoNewPrivileges
              || sc.UMask != "0077"
            ) "${unit} isolation mismatch"
            ++ lib.optional (
              !lib.all (file: lib.elem "${hmYi.home-files}/${file}:${home}/${file}" sc.BindReadOnlyPaths) (
                [ ".agents" ] ++ files
              )
            ) "${unit} missing read-only policy mounts"
            ++ lib.optional (
              location.proxyPass != "http://127.0.0.1:${toString port}"
              || !lib.hasInfix ''if ($http_remote_user != "yi") { return 403; }'' location.extraConfig
            ) "${unit} route or identity guard mismatch"
          ) agentFiles
        )
      else
        let
          leakedSysPkgs = leakedAgentPkgs cfg.environment.systemPackages;
        in
        lib.optional opencodeSvc "services.opencode.enable must be false"
        ++ lib.optional dshSvc "services.dsh.enable must be false"
        ++ lib.optional (
          leakedSysPkgs != [ ]
        ) "environment.systemPackages carries agent packages: ${toString leakedSysPkgs}"
        ++ lib.concatLists (lib.mapAttrsToList hmNonOrchestratorIssues (cfg.home-manager.users or { }))
        ++ lib.optional hasDeepseekSecret "sops.secrets.\"tokens/deepseek\" must not exist"
        ++ lib.concatMap (
          secret: lib.optional (cfg.sops.secrets ? ${secret}) "sops.secrets.${secret} must not exist"
        ) generatedSecrets;
  in
  contractIssues "ai-orchestrator-placement" host issues
) (lib.attrNames self.nixosConfigurations)
++ [
  (contractIssues "ai-orchestrator-placement" "yijia" (
    hmNonOrchestratorIssues "yijia" self.homeConfigurations.yijia.config
  ))
]
++ lib.mapAttrsToList (
  host: units:
  let
    hostServices = self.nixosConfigurations.${host}.config.systemd.services;
    missing = lib.filter (unit: !(hostServices ? ${unit})) units;
  in
  contractIssues "ai-units-exist" host (
    lib.optional (
      missing != [ ]
    ) "monitoring.aiUnits missing from systemd.services: ${toString missing}"
  )
) addresses.monitoring.aiUnits
