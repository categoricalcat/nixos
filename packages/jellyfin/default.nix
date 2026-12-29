{ lib, callPackage }:
let
  mkTsPackage = callPackage ../../nix/mk-ts-package.nix { };
in
mkTsPackage {
  pname = "jellyfin-reconcile";
  srcDir = "jellyfin";
  runtimeFiles = [
    "client.ts"
    "merge.ts"
    "package.json"
    "reconcile.ts"
    "resources.ts"
    "seed-apikey.ts"
  ];
  binaries = {
    jellyfin-reconcile = "reconcile.ts";
    jellyfin-seed-apikey = "seed-apikey.ts";
  };

  meta = {
    description = "Declarative Jellyfin v12.4 REST API reconciler and SQLite API key seeder";
    license = lib.licenses.mit;
    mainProgram = "jellyfin-reconcile";
  };
}
