{
  lib,
  stdenv,
  callPackage,
  makeWrapper,
  nodejs_26,
  typescript,
}:

let
  # Vendored @types/node + undici-types tree, shared with packages/arr,
  # packages/firecrawl-mcp, and the devshell (nix/node-types.nix).
  nodeModules = callPackage ../../nix/node-types.nix { };
in
stdenv.mkDerivation {
  pname = "hydra-bridge";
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
  sourceRoot = "source/hydra-bridge";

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
    node --disable-warning=ExperimentalWarning --test *.test.ts
    runHook postCheck
  '';

  # Runtime modules only; *.test.ts stay out.
  installPhase = ''
    runHook preInstall
    install -Dm644 -t $out/lib/hydra-bridge \
      cache.ts cli.ts deploy-gate.ts hydra.ts live-log.ts package.json status.ts
    # Silence node:sqlite ExperimentalWarning so JSON stdout/stderr stays clean.
    makeWrapper ${lib.getExe nodejs_26} $out/bin/hydra-bridge \
      --add-flags "--disable-warning=ExperimentalWarning" \
      --add-flags "$out/lib/hydra-bridge/cli.ts"
    runHook postInstall
  '';

  # Verify the wrapper resolves and links its full ESM import graph under Node 26.
  installCheckPhase = ''
    runHook preInstallCheck
    rc=0
    "$out/bin/hydra-bridge" 2>/dev/null || rc=$?
    [ "$rc" -eq 2 ]
    runHook postInstallCheck
  '';

  meta = {
    description = "Thin Hydra <-> Forgejo status reporter, jobset reconciler, and isolated Harmonia cache DB sync";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "hydra-bridge";
  };
}
