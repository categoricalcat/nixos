{
  lib,
  callPackage,
  util-linux,
}:
let
  mkTsPackage = callPackage ../../nix/mk-ts-package.nix { };
  nodeFlags = [ "--disable-warning=ExperimentalWarning" ];
in
mkTsPackage {
  pname = "ci-bridge";
  inherit nodeFlags;
  testFlags = nodeFlags;
  extraNativeBuildInputs = [ util-linux ];
  extraWrapperArgs = [
    "--suffix"
    "PATH"
    ":"
    (lib.makeBinPath [ util-linux ])
  ];
  runtimeFiles = [
    "build.ts"
    "cache.ts"
    "cli.ts"
    "common.ts"
    "deploy-gate.ts"
    "eval.ts"
    "package.json"
    "publish.ts"
  ];
  binaries.ci-bridge = "cli.ts";
  meta = {
    description = "Forgejo Actions Nix CI bridge (eval, distributed build fallback, isolated Harmonia cache publish, CD gate)";
    license = lib.licenses.mit;
    mainProgram = "ci-bridge";
  };
}
