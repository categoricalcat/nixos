{
  lib,
  stdenv,
  callPackage,
  makeWrapper,
  nodejs_26,
  typescript,
}:

let
  nodeModules = callPackage ../../nix/node-types.nix { };
in
stdenv.mkDerivation {
  pname = "digarr-reconcile";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      (lib.fileset.fileFilter (file: file.hasExt "ts") ./.)
      ./package.json
      ./tsconfig.json
      ../eslint/tsconfig
    ];
  };
  sourceRoot = "source/digarr";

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
    tsc -p tsconfig.json
    runHook postBuild
  '';

  checkPhase = ''
    runHook preCheck
    node --test *.test.ts
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm644 -t $out/lib/digarr \
      client.ts merge.ts package.json reconcile.ts
    makeWrapper ${lib.getExe nodejs_26} $out/bin/digarr-reconcile \
      --add-flags "$out/lib/digarr/reconcile.ts"
    runHook postInstall
  '';

  installCheckPhase = ''
    runHook preInstallCheck
    rc=0
    "$out/bin/digarr-reconcile" 2>/dev/null || rc=$?
    [ "$rc" -eq 2 ]
    runHook postInstallCheck
  '';

  meta = {
    description = "Declarative Digarr REST API reconciler for Lidarr, Jellyfin, slskd, and local AI";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "digarr-reconcile";
  };
}
