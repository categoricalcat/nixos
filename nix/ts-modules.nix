# Shared node_modules symlink trees for TypeScript typechecking, tests, runtime
# Effect resolution, and the developer shell.
{
  callPackage,
  linkFarm,
}:
let
  nodeTypes = callPackage ./node-types.nix { };
  effect = callPackage ./effect.nix { };
in
{
  inherit effect nodeTypes;

  # Compile-time Node globals plus Effect runtime for tsc, tests, and editors.
  dev = linkFarm "ts-dev-node-modules" [
    {
      name = "@types/node";
      path = "${nodeTypes}/node_modules/@types/node";
    }
    {
      name = "undici-types";
      path = "${nodeTypes}/node_modules/undici-types";
    }
    {
      name = "effect";
      path = "${effect}/node_modules/effect";
    }
  ];

  # Production runtime closure omits @types/node and undici-types.
  runtime = linkFarm "ts-runtime-node-modules" [
    {
      name = "effect";
      path = "${effect}/node_modules/effect";
    }
  ];
}
