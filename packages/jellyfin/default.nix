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
  pname = "jellyfin-reconcile";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      (lib.fileset.fileFilter (file: file.hasExt "ts") ./.)
      ./package.json
      ./tsconfig.json
      ../ts-lib/tsconfig
    ];
  };
  sourceRoot = "source/jellyfin";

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
    install -Dm644 -t $out/lib/jellyfin \
      client.ts guards.ts merge.ts outcome.ts package.json reconcile.ts \
      resources.ts seed-apikey.ts
    makeWrapper ${lib.getExe nodejs_26} $out/bin/jellyfin-reconcile \
      --add-flags "$out/lib/jellyfin/reconcile.ts"
    makeWrapper ${lib.getExe nodejs_26} $out/bin/jellyfin-seed-apikey \
      --add-flags "$out/lib/jellyfin/seed-apikey.ts"
    runHook postInstall
  '';

  installCheckPhase = ''
    runHook preInstallCheck
    for bin in jellyfin-reconcile jellyfin-seed-apikey; do
      rc=0
      "$out/bin/$bin" 2>/dev/null || rc=$?
      [ "$rc" -eq 2 ]
    done
    runHook postInstallCheck
  '';

  meta = {
    description = "Declarative Jellyfin v12.4 REST API reconciler and SQLite API key seeder";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "jellyfin-reconcile";
  };
}
