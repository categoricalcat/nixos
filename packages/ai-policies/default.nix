{
  lib,
  linkFarm,
  writeText,
  orchestrator ? false,
}:
let
  inherit (import ./catalog.nix { inherit lib; }) skills rules markdown;
  skillRoots = [
    ".gemini/config/skills"
    ".cursor/skills"
    ".agents/skills"
    ".claude/skills"
  ]
  ++ lib.optional orchestrator ".opencode/skills";

  skillFiles = lib.concatMapAttrs (
    name: policy:
    let
      inherit (policy) body references ruleRefs;
      files = {
        "SKILL.md" = writeText "${name}-skill.md" (
          ''
            ---
            name: ${name}
            description: ${builtins.toJSON policy.description}
            ---

          ''
          + body
          + lib.optionalString (ruleRefs != [ ]) ''

            ## Required rules

            Load only if missing: ${
              lib.concatMapStringsSep ", " (rule: "[${rule}](../${rule}/SKILL.md)") ruleRefs
            }.
          ''
        );
      }
      // lib.mapAttrs' (ref: lib.nameValuePair "references/${ref}") references;
    in
    assert lib.all (
      rule: lib.assertMsg (rules ? ${rule} && rule != name) "${name}: invalid ruleRef ${rule}"
    ) ruleRefs;
    assert lib.all (
      ref: lib.assertMsg (lib.hasInfix "](references/${ref})" body) "${name}: unlinked reference ${ref}"
    ) (lib.attrNames references);
    lib.concatMapAttrs (
      file: source: lib.genAttrs (map (dir: "${dir}/${name}/${file}") skillRoots) (_: source)
    ) files
  ) skills;
in
linkFarm "ai-policies" (
  skillFiles
  // lib.concatMapAttrs (name: policy: {
    ".cursor/rules/${name}.mdc" = writeText "${name}.mdc" (
      "---\nalwaysApply: true\n---\n\n" + policy.body
    );
    ".claude/rules/${name}.md" = writeText "${name}.md" policy.body;
  }) rules
  // lib.genAttrs [
    ".gemini/GEMINI.md"
    ".grok/AGENTS.md"
    ".config/zed/AGENTS.md"
  ] (_: writeText "agent-rules.md" markdown)
  // lib.optionalAttrs orchestrator (
    lib.genAttrs
      [
        ".config/opencode/AGENTS.md"
        ".dsh/AGENTS.md"
      ]
      (
        _:
        writeText "orchestrator-AGENTS.md" (markdown + "\n" + builtins.readFile ./prompts/orchestration.md)
      )
  )
)
