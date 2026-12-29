{
  lib,
  stdenv,
  callPackage,
  makeWrapper,
  nodejs_26,
  typescript,
  util-linux,
}:

let
  # Vendored @types/node + undici-types tree, shared with the other TypeScript
  # packages and the devshell.
  nodeModules = callPackage ../../nix/node-types.nix { };
in
stdenv.mkDerivation {
  pname = "ci-bridge";
  version = "0.1.0";

  # Only build inputs, so editing default.nix never changes the store hash.
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      (lib.fileset.fileFilter (file: file.hasExt "ts") ./.)
      ./package.json
      ./tsconfig.json
      ../eslint/tsconfig
    ];
  };
  sourceRoot = "source/ci-bridge";

  strictDeps = true;

  nativeBuildInputs = [
    makeWrapper
    nodejs_26
    typescript
    util-linux
  ];

  doCheck = true;
  doInstallCheck = true;

  buildPhase = ''
    runHook preBuild

    ln -s ${nodeModules}/node_modules node_modules

    # Strictest gate: any type error fails the build (noEmit; node runs the
    # .ts itself via native type stripping).
    tsc -p tsconfig.json
    runHook postBuild
  '';

  checkPhase = ''
    runHook preCheck
    node --disable-warning=ExperimentalWarning --test *.test.ts
    runHook postCheck
  '';

  # Runtime modules only; *.test.ts stay out.
  installPhase = ''
    runHook preInstall
    install -Dm644 -t $out/lib/ci-bridge \
      build.ts cache.ts cli.ts common.ts deploy-gate.ts eval.ts outcome.ts package.json publish.ts
    # Silence node:sqlite ExperimentalWarning so JSON stdout/stderr stays clean.
    makeWrapper ${lib.getExe nodejs_26} $out/bin/ci-bridge \
      --suffix PATH : ${lib.makeBinPath [ util-linux ]} \
      --add-flags "--disable-warning=ExperimentalWarning" \
      --add-flags "$out/lib/ci-bridge/cli.ts"
    runHook postInstall
  '';

  # Verify the wrapper resolves and links its full ESM import graph under Node 26.
  installCheckPhase = ''
    runHook preInstallCheck
    rc=0
    "$out/bin/ci-bridge" 2>/dev/null || rc=$?
    [ "$rc" -eq 2 ]
    runHook postInstallCheck
  '';

  meta = {
    description = "Forgejo Actions Nix CI bridge (eval, distributed build fallback, isolated Harmonia cache publish, CD gate)";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "ci-bridge";
  };
}
