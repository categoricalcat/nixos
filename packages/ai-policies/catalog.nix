{ lib }:
let
  inherit (lib.importJSON ./catalog.json) mandatory tasks;
  ruleNames = [ "etiquette" ] ++ lib.remove "etiquette" (lib.attrNames mandatory);
  skills = lib.mapAttrs (
    name: description:
    let
      dir = ./. + "/${name}";
      refs = dir + "/references";
    in
    {
      inherit description;
      body = builtins.readFile (dir + "/body.md");
      ruleRefs = if tasks ? ${name} then ruleNames else lib.optional (name != "etiquette") "etiquette";
      references = lib.optionalAttrs (builtins.pathExists refs) (
        lib.mapAttrs (ref: _: refs + "/${ref}") (
          lib.filterAttrs (_: type: type == "regular") (builtins.readDir refs)
        )
      );
    }
  ) (mandatory // tasks);
in
{
  inherit skills;
  rules = lib.getAttrs ruleNames skills;
  markdown = ''
    ${lib.concatMapStringsSep "\n" (name: skills.${name}.body) ruleNames}
    ## Task-specific guidance

    Read matching skills before acting and follow only the references their routing requires. Do not reload identical instructions.

    ${lib.concatMapAttrsStringSep "\n" (
      name: description: "- [${name}](~/.agents/skills/${name}/SKILL.md): ${description}"
    ) tasks}
  '';
}
