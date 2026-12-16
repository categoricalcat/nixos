{
  pkgs,
  lib,
  osConfig ? null,
  ...
}:
let
  inherit
    (pkgs.callPackage ./. {
      orchestrator = osConfig != null && osConfig.networking.hostName == "yifuwuqi";
    })
    entries
    ;
  installer = pkgs.writeShellApplication {
    name = "activate-ai-policies";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.diffutils
    ];
    text = builtins.readFile ./activate.sh;
  };
  policyPhase = phase: ''
    ${
      lib.optionalString (phase != "check") "run "
    }${lib.getExe installer} ${phase} "$newGenPath" "''${oldGenPath-}"
  '';
in
{
  home = {
    file = lib.mapAttrs (_: source: {
      inherit source;
      # Our preflight compares against the previous generation. HM only
      # compares against the new contents, which rejects legitimate upgrades.
      force = true;
    }) entries;
    extraBuilderCommands = ''
      ln -s ${pkgs.writeText "ai-policy-paths" (lib.concatLines (lib.attrNames entries))} "$out/ai-policy-paths"
    '';
    activation = {
      checkAgentPolicies = lib.hm.dag.entryBefore [ "checkLinkTargets" ] (policyPhase "check");
      releaseAgentPolicies = lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] (
        policyPhase "release"
      );
      realizeAgentPolicies = lib.hm.dag.entryAfter [ "linkGeneration" ] (policyPhase "realize");
    };
  };
}
