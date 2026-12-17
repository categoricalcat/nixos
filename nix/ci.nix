{ self, lib, ... }:
let
  system = "x86_64-linux";
  prefixed = prefix: lib.mapAttrs' (name: lib.nameValuePair "${prefix}-${name}");
  # Reject duplicate job names across groups instead of silently overwriting.
  mergeDisjoint = builtins.foldl' (
    acc: group:
    let
      collisions = lib.intersectLists (lib.attrNames acc) (lib.attrNames group);
    in
    if collisions != [ ] then
      throw "hydraJobs naming collision: ${lib.concatStringsSep ", " collisions}"
    else
      acc // group
  ) { };
in
{
  flake.hydraJobs = mergeDisjoint [
    self.checks.${system}
    (prefixed "nixos" (
      lib.mapAttrs (_: host: host.config.system.build.toplevel) self.nixosConfigurations
    ))
    (prefixed "deploy" (lib.mapAttrs (_: node: node.profiles.system.path) self.deploy.nodes))
    # package-<name> already lives in checks, so flake check and hydraJobs
    # build the same derivation.
    (prefixed "shell" self.devShells.${system})
  ];
}
