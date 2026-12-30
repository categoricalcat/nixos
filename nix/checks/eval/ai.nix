{
  self,
  lib,
  contractIssues,
  ...
}:
# Only yifuwuqi orchestrates AI agents (opencode and dsh). Client hosts, edge
# hosts, and standalone homeConfigurations.yijia carry no opencode/dsh
# daemons, CLI packages, Home Manager files, or agent secrets; yifuwuqi keeps
# both daemons and both secrets. Services use immutable tools and private homes.
let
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
    hasOpencodeSecret = cfg.sops.secrets ? "passwords/opencode";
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
        ++ lib.optional (!hasOpencodeSecret) "sops.secrets.\"passwords/opencode\" missing"
        ++
          lib.concatMap
            (
              unit:
              let
                service = cfg.systemd.services.${unit};
                sc = service.serviceConfig;
                unitPath = lib.splitString ":" (service.environment.PATH or "");
                home = "/var/lib/${unit}";
                requiredFiles = {
                  opencode = [
                    ".config/opencode"
                    ".opencode/skills"
                  ];
                  dsh = [
                    ".dsh/AGENTS.md"
                    ".dsh/cordis.patch.yml"
                  ];
                };
              in
              lib.optional (
                !lib.elem "/run/current-system/sw/bin" unitPath
              ) "${unit}.service PATH missing /run/current-system/sw/bin"
              ++ lib.optional (
                hmYi == null || !lib.elem "${hmYi.home.path}/bin" unitPath
              ) "${unit}.service PATH missing immutable tools"
              ++ lib.optional (
                sc.User != unit
                || sc.Group != unit
                || !sc.ProtectHome
                || !sc.RemoveIPC
                || !sc.NoNewPrivileges
                || !cfg.users.users.${unit}.isSystemUser
                || cfg.users.users.${unit}.home != home
                || service.environment.HOME != home
                || sc.WorkingDirectory != home
                || sc.StateDirectory != unit
                || sc.StateDirectoryMode != "0700"
                || sc.UMask != "0077"
              ) "${unit}.service requires a dedicated account and private home"
              ++ lib.optional (
                hmYi == null
                || !(lib.all (file: lib.elem "${hmYi.home-files}/${file}:${home}/${file}" sc.BindReadOnlyPaths) (
                  [ ".agents" ] ++ requiredFiles.${unit}
                ))
              ) "${unit}.service must mount the managed policies and configuration read-only"
            )
            [
              "opencode"
              "dsh"
            ]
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
        ++ lib.optional hasOpencodeSecret "sops.secrets.\"passwords/opencode\" must not exist";
  in
  contractIssues "ai-orchestrator-placement" host issues
) (lib.attrNames self.nixosConfigurations)
++ [
  (contractIssues "ai-orchestrator-placement" "yijia" (
    hmNonOrchestratorIssues "yijia" self.homeConfigurations.yijia.config
  ))
]
