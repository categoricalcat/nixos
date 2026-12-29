{ lib, callPackage }:
let
  mkTsPackage = callPackage ../../nix/mk-ts-package.nix { };
in
mkTsPackage {
  pname = "digarr-reconcile";
  srcDir = "digarr";
  runtimeFiles = [
    "client.ts"
    "merge.ts"
    "package.json"
    "reconcile.ts"
  ];
  binaries = {
    digarr-reconcile = "reconcile.ts";
  };

  meta = {
    description = "Declarative Digarr REST API reconciler for Lidarr, Jellyfin, slskd, and local AI";
    license = lib.licenses.mit;
    mainProgram = "digarr-reconcile";
  };
}
