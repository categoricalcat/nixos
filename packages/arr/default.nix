{ lib, callPackage }:
let
  mkTsPackage = callPackage ../../nix/mk-ts-package.nix { };
in
mkTsPackage {
  pname = "arr";
  runtimeFiles = [
    "app.ts"
    "fields.ts"
    "media-audit.ts"
    "media-graph.ts"
    "media-io.ts"
    "media-rm.ts"
    "package.json"
    "profiles.ts"
    "prowlarr.ts"
    "reconcile.ts"
    "seerr-overlay.ts"
    "servarr.ts"
    "targets.ts"
  ];
  binaries = {
    arr-reconcile = "reconcile.ts";
    seerr-settings-overlay = "seerr-overlay.ts";
    media-audit = "media-audit.ts";
    arr-pressure = "media-io.ts";
    media-rm = "media-rm.ts";
  };

  meta = {
    description = "Declarative Servarr API reconciler and Seerr loopback settings overlay";
    license = lib.licenses.mit;
    mainProgram = "arr-reconcile";
  };
}
