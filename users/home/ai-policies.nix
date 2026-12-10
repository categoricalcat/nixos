{
  pkgs,
  lib,
  osConfig ? null,
  ...
}:
let
  onYifuwuqi = osConfig != null && osConfig.networking.hostName == "yifuwuqi";
  policyRoot = ../../modules/services/ai/policies;

  policies = {
    etiquette = {
      description = "Agent work etiquette — universally binding on ALL and ANY agents: evidence-grounded claims, deterministic spec compliance, non-destructive verification, where plans go, finding files with fd/rg, scratch scripts in /tmp/ai, diff-visible file moves (mv + git add -N), and what agents never do (git stage/commit/push/author, sudo, system activation/deploy, raw ssh, reading secrets). Always active.";
      isRule = true;
      isSkill = true;
    };
    code-quality = {
      description = "Proactively detect and refactor duplicated code and cyclomatic complexity. Always active, language-agnostic.";
      isRule = true;
      isSkill = true;
      ruleRefs = [ "etiquette" ];
    };
    verbosity = {
      description = "Keep replies low-verbosity: deliver complete information directly, scannably, and without filler. Always active.";
      isRule = true;
      isSkill = true;
      ruleRefs = [ "etiquette" ];
    };
    nixos = {
      description = "Authoring, refactoring, and reviewing Nix code, NixOS/Home Manager modules, packages, overlays, and flakes. Read /etc/nix/inputs (including nixpkgs/lib, pkgs/pkgs-lib/formats.nix, and trivial-builders) before writing custom helpers or searching online; follow nix.dev/Nixpkgs/RFC 166 conventions, verify with nix fmt/deadnix/statix and a narrow nix eval, never run nixos-rebuild switch, and verify which host you are on.";
      isRule = false;
      isSkill = true;
      ruleRefs = [
        "etiquette"
        "code-quality"
        "verbosity"
      ];
    };
    fp-check = {
      description = "Category theory (explanations, exercises, categorical design), functional-programming abstractions (functors, monads, folds, natural transformations), formal specifications, property-based testing, dependent types, and proof assistants (Lean, Rocq, Agda, Idris). Separates generated, compiled, tested, and proven evidence. Not for routine coding outside these topics.";
      isRule = false;
      isSkill = true;
      ruleRefs = [
        "etiquette"
        "code-quality"
        "verbosity"
      ];
    };
  };

  resolvedPolicies = lib.mapAttrs (
    name: meta:
    let
      dir = policyRoot + "/${name}";
      refsDir = dir + "/references";
    in
    {
      ruleRefs = [ ];
    }
    // meta
    // {
      body = builtins.readFile (dir + "/body.md");
      references = lib.optionalAttrs (builtins.pathExists refsDir) (
        lib.mapAttrs (ref: _: refsDir + "/${ref}") (
          lib.filterAttrs (_: type: type == "regular") (builtins.readDir refsDir)
        )
      );
    }
  ) policies;

  skillPolicies = lib.filterAttrs (_: p: p.isSkill) resolvedPolicies;
  rulePolicies = lib.filterAttrs (_: p: p.isRule) resolvedPolicies;

  agentSkillDirs = [
    ".gemini/config/skills"
    ".cursor/skills"
    ".agents/skills"
    ".claude/skills"
  ]
  ++ lib.optional onYifuwuqi ".opencode/skills";

  skillFiles = skill: file: map (target: "${target}/${skill}/${file}") agentSkillDirs;
  skillPaths = name: skillFiles name "SKILL.md";
  # OpenCode 2 has no per-rule directory: always-on rules reach it as
  # ~/.config/opencode/AGENTS.md (below) and as skills.
  rulePaths = name: [
    ".cursor/rules/${name}.mdc"
    ".claude/rules/${name}.md"
    ".agents/rules/${name}.md"
    ".gemini/config/rules/${name}.md"
  ];

  makePolicyFile =
    kind: extraFrontmatter: name: policy:
    pkgs.writeText "${name}-${kind}.md" ''
      ---
      ${extraFrontmatter}description: ${builtins.toJSON policy.description}
      ---

      ${policy.body}
    '';

  makeSkillFile =
    name: policy:
    let
      inherit (policy) ruleRefs;
      linkedRules = lib.optionalString (ruleRefs != [ ]) ''

        ## Linked rules

        ${lib.concatMapStringsSep "\n" (rule: "- Follow the [${rule}](../${rule}/SKILL.md) rule.") ruleRefs}
      '';
    in
    assert lib.all (
      rule:
      lib.assertMsg (
        rulePolicies ? ${rule} && skillPolicies ? ${rule}
      ) "${name}: ruleRef ${rule} must be a rule and a skill"
    ) ruleRefs;
    assert lib.all (
      ref:
      lib.assertMsg (lib.hasInfix "](references/${ref})" policy.body) "${name}: references/${ref} is not linked from its body"
    ) (lib.attrNames policy.references);
    makePolicyFile "skill" "name: ${name}\n" name (policy // { body = policy.body + linkedRules; });
  makeRuleFile = name: policy: makePolicyFile "rule" "alwaysApply: true\n" name policy;

  distribute =
    pathsFor: makeFile: policySet:
    lib.concatMapAttrs (
      name: policy:
      let
        file = makeFile name policy;
      in
      lib.genAttrs (pathsFor name) (_: file)
    ) policySet;

  referenceFiles = lib.concatMapAttrs (
    skill: policy: distribute (ref: skillFiles skill "references/${ref}") (_: lib.id) policy.references
  ) skillPolicies;

  # Always-on rule policies assembled into a single markdown document for
  # runners that load one global AGENTS.md (Zed everywhere; OpenCode 2 and
  # DeepSeek Harness on yifuwuqi, with the cross-GPU orchestration prompt
  # appended). Skills reach Zed and dsh via ~/.agents/skills (agentSkillDirs).
  rulesMarkdown = lib.concatMapAttrsStringSep "\n" (
    name: policy: "# ${name}\n\n${policy.body}"
  ) rulePolicies;
  orchestratorAgentsFile = pkgs.writeText "orchestrator-AGENTS.md" (
    rulesMarkdown + "\n" + builtins.readFile ../../modules/services/ai/orchestration-prompt.md
  );

  agentFiles =
    (distribute skillPaths makeSkillFile skillPolicies)
    // (distribute rulePaths makeRuleFile rulePolicies)
    // referenceFiles
    // lib.optionalAttrs (rulePolicies != { }) (
      {
        ".config/zed/AGENTS.md" = pkgs.writeText "AGENTS.md" rulesMarkdown;
      }
      // lib.optionalAttrs onYifuwuqi (
        lib.genAttrs [
          ".config/opencode/AGENTS.md"
          ".dsh/AGENTS.md"
        ] (_: orchestratorAgentsFile)
      )
    );
in
{
  home = {
    file = lib.mapAttrs (_path: src: {
      source = src;
      force = true;
    }) agentFiles;

    activation.realizeAgentPolicies = lib.hm.dag.entryAfter [ "linkGeneration" ] (
      ''
        files=(
        ${lib.concatMapStringsSep "\n" (f: "  ${lib.escapeShellArg f}") (builtins.attrNames agentFiles)}
        )
        for relPath in "''${files[@]}"; do
          target="$HOME/$relPath"
          if [ -e "$target.bkp" ]; then
            run rm -f "$target.bkp"
          fi
          if [ -L "$target" ]; then
            src="$(readlink -f "$target")"
            dir="$(dirname "$target")"
            run install -d -m 0755 "$dir"
            run rm -f "$target"
            run install -m 0444 "$src" "$target"
          fi
        done
      ''
      + lib.optionalString (!onYifuwuqi) ''
        # Replacing HM symlinks with 0444 regular files prevents linkGeneration
        # from pruning retired orchestrator-only paths on client hosts.
        run rm -rf \
          "$HOME/.opencode/skills" \
          "$HOME/.config/opencode/AGENTS.md" \
          "$HOME/.dsh/AGENTS.md"
      ''
    );
  };
}
