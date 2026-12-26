{
  self,
  lib,
  inputs,
  ...
}:
let
  homes =
    lib.concatMapAttrs (
      host: system:
      lib.mapAttrs' (user: lib.nameValuePair "${user}@${host}") (system.config.home-manager.users or { })
    ) self.nixosConfigurations
    // lib.mapAttrs (_: home: home.config) self.homeConfigurations;
  policyFiles =
    home:
    lib.mapAttrs' (_: file: lib.nameValuePair file.target (home.lib.file.sourceStorePath file)) (
      lib.filterAttrs (
        _: file:
        file.enable
        &&
          builtins.match "[.](agents|cursor|claude|gemini/config|opencode)/(rules/.*|skills/.*/.*)|[.](config/(zed|opencode)|codex|dsh|grok|gemini)/(AGENTS|GEMINI).md" file.target
          != null
      ) home.home.file
    );
in
{
  perSystem =
    { pkgs, config, ... }:
    let
      mkFixture =
        hostName:
        (inputs.home-manager.lib.homeManagerConfiguration {
          inherit pkgs;
          extraSpecialArgs = {
            osConfig = {
              networking.hostName = hostName;
            };
          };
          modules = [
            ./home.nix
            {
              home = {
                username = "fixture";
                homeDirectory = "/home/fixture";
                stateVersion = "26.11";
              };
            }
          ];
        }).config;
      mkGeneration =
        name: hm:
        pkgs.runCommandLocal "policy-fixture-${name}" { } ''
          mkdir -p "$out"
          ln -s ${pkgs.linkFarm "home-manager-files" (policyFiles hm)} "$out/home-files"
          ${hm.home.extraBuilderCommands}
        '';
      fixture = mkFixture "client";
      orchestratorFixture = mkFixture "yifuwuqi";
    in
    {
      packages.ai-policies = pkgs.callPackage ./. { };

      checks.ai-policies =
        assert lib.all
          (
            file:
            lib.assertMsg (!builtins.pathExists (../../. + "/${file}")) "${file}: user-scope policies only"
          )
          [
            "AGENTS.md"
            "CLAUDE.md"
            "GEMINI.md"
          ];
        pkgs.runCommandLocal "check-ai-policies"
          {
            nativeBuildInputs = [
              pkgs.nodejs_26
              pkgs.typescript
            ];
            profiles = builtins.toJSON (lib.mapAttrs (_: policyFiles) homes);
            passAsFile = [ "profiles" ];
            preview = config.packages.ai-policies;
            generation = mkGeneration "client" fixture;
            orchestratorGeneration = mkGeneration "orchestrator" orchestratorFixture;
            legacyFiles = pkgs.linkFarm "home-manager-files" (
              lib.genAttrs [
                ".cursor/rules/etiquette.mdc"
                ".gemini/config/rules/etiquette.md"
                ".agents/rules/code-quality.md"
                ".opencode/skills/nixos/SKILL.md"
                ".opencode/skills/foreign/SKILL.md"
                ".config/opencode/AGENTS.md"
                ".dsh/AGENTS.md"
              ] (_: pkgs.writeText "legacy-rule" "previous contents")
            );
            # Exercise only the policy and pinned HM file hooks, never a system activation.
            activate = lib.getExe (
              pkgs.writeShellApplication {
                name = "fixture-link-policies";
                runtimeInputs = [ pkgs.gettext ];
                extraShellCheckFlags = [ "-x" ];
                text = ''
                  newGenPath=$1
                  if [[ $# == 2 ]]; then oldGenPath=$2; fi
                  export HOME_MANAGER_BACKUP_EXT=bkp HOME_MANAGER_BACKUP_OVERWRITE=1 HOME_MANAGER_BACKUP_COMMAND="" VERBOSE_ARG=""
                  ${fixture.lib.bash.initHomeManagerLib}
                  ${lib.concatMapStringsSep "\n" (name: fixture.home.activation.${name}.data) [
                    "checkAgentPolicies"
                    "checkLinkTargets"
                    "releaseAgentPolicies"
                    "linkGeneration"
                    "realizeAgentPolicies"
                  ]}
                '';
              }
            );
          }
          ''
            set -o pipefail
            bash ${./activation-test.sh}
            cd ${
              lib.fileset.toSource {
                root = ../../.;
                fileset = lib.fileset.unions [
                  ../eslint/tsconfig
                  (lib.fileset.fileFilter (f: f.hasExt "md" || f.hasExt "json" || f.hasExt "ts") ./.)
                ];
              }
            }
            tsc -p packages/ai-policies --typeRoots ${
              pkgs.callPackage ../../nix/node-types.nix { }
            }/node_modules/@types
            node --test --test-reporter=spec packages/ai-policies/*.test.ts | tee "$out"
          '';
    };
}
