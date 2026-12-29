{
  lib,
  stdenv,
  callPackage,
  makeWrapper,
  nodejs_26,
  typescript,
}:

let
  # Vendored @types/node + undici-types tree, shared with the other TypeScript
  # packages and the devshell; dev-time types only, nothing is
  # installed at runtime.
  nodeModules = callPackage ../../nix/node-types.nix { };
in
stdenv.mkDerivation {
  pname = "arr";
  version = "0.1.0";

  # Only the build inputs, so editing default.nix never changes the store hash.
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      (lib.fileset.fileFilter (file: file.hasExt "ts") ./.)
      ./package.json
      ./tsconfig.json
      ../ts-lib/tsconfig
    ];
  };
  sourceRoot = "source/arr";

  strictDeps = true;

  nativeBuildInputs = [
    makeWrapper
    nodejs_26
    typescript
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
    node --test *.test.ts
    runHook postCheck
  '';

  # Runtime modules only; the *.test.ts files and test-support.ts stay out.
  installPhase = ''
    runHook preInstall
    install -Dm644 -t $out/lib/arr \
      app.ts credentials.ts fields.ts guards.ts media-audit.ts media-graph.ts \
      media-io.ts media-rm.ts outcome.ts package.json profiles.ts prowlarr.ts \
      reconcile.ts seerr-overlay.ts servarr.ts targets.ts
    makeWrapper ${lib.getExe nodejs_26} $out/bin/arr-reconcile \
      --add-flags "$out/lib/arr/reconcile.ts"
    makeWrapper ${lib.getExe nodejs_26} $out/bin/seerr-settings-overlay \
      --add-flags "$out/lib/arr/seerr-overlay.ts"
    makeWrapper ${lib.getExe nodejs_26} $out/bin/media-audit \
      --add-flags "$out/lib/arr/media-audit.ts"
    makeWrapper ${lib.getExe nodejs_26} $out/bin/media-rm \
      --add-flags "$out/lib/arr/media-rm.ts"
    runHook postInstall
  '';

  # Every wrapper must resolve and link its full $out/lib/arr ESM import graph
  # under Node 26 before reaching the no-arg exit-2 usage guard.
  installCheckPhase = ''
    runHook preInstallCheck
    for bin in arr-reconcile seerr-settings-overlay media-audit media-rm; do
      rc=0
      "$out/bin/$bin" 2>/dev/null || rc=$?
      [ "$rc" -eq 2 ]
    done
    runHook postInstallCheck
  '';

  meta = {
    description = "Declarative Servarr API reconciler and Seerr loopback settings overlay";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "arr-reconcile";
  };
}
