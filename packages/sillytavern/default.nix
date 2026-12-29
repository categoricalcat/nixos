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
  pname = "sillytavern-tools";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      (lib.fileset.fileFilter (file: file.hasExt "ts") ./.)
      ./logit-bias-manifest.json
      ./package.json
      ./tsconfig.json
      ./tsconfig.client.json
      ./tsconfig.plugin.json
      ../eslint/tsconfig
    ];
  };
  sourceRoot = "source/sillytavern";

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
    tsc -p tsconfig.client.json
    tsc -p tsconfig.plugin.json
    runHook postBuild
  '';

  checkPhase = ''
    runHook preCheck
    node --test *.test.ts
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm644 -t $out/lib/sillytavern \
      cli.ts community-preset.ts community-preset.check.ts guards.ts json.ts \
      logit-bias.check.ts outcome.ts package.json preset-build.ts \
      pt-br-preset.ts settings-overlay.ts settings-overlay.check.ts \
      test-support.ts theme-font.ts theme-font.check.ts
    install -Dm644 dist/client/logit-bias-client.js \
      $out/share/sillytavern/logit-bias-client.js
    install -Dm644 dist/plugin/managed-logit-bias.js \
      $out/share/sillytavern/managed-logit-bias.mjs
    install -Dm644 logit-bias-manifest.json \
      $out/share/sillytavern/logit-bias-manifest.json
    makeWrapper ${lib.getExe nodejs_26} $out/bin/sillytavern-settings-overlay \
      --add-flags "$out/lib/sillytavern/settings-overlay.ts"
    makeWrapper ${lib.getExe nodejs_26} $out/bin/sillytavern-theme-font \
      --add-flags "$out/lib/sillytavern/theme-font.ts"
    makeWrapper ${lib.getExe nodejs_26} $out/bin/sillytavern-community-preset \
      --add-flags "$out/lib/sillytavern/community-preset.ts"
    makeWrapper ${lib.getExe nodejs_26} $out/bin/sillytavern-pt-br-preset \
      --add-flags "$out/lib/sillytavern/pt-br-preset.ts"
    makeWrapper ${lib.getExe nodejs_26} $out/bin/sillytavern-preset-build \
      --add-flags "$out/lib/sillytavern/preset-build.ts"
    runHook postInstall
  '';

  installCheckPhase = ''
    runHook preInstallCheck
    for bin in \
      sillytavern-settings-overlay \
      sillytavern-theme-font \
      sillytavern-community-preset \
      sillytavern-pt-br-preset \
      sillytavern-preset-build
    do
      rc=0
      "$out/bin/$bin" 2>/dev/null || rc=$?
      [ "$rc" -eq 2 ]
    done
    test -f $out/share/sillytavern/logit-bias-client.js
    test -f $out/share/sillytavern/managed-logit-bias.mjs
    runHook postInstallCheck
  '';

  meta = {
    description = "SillyTavern settings overlay, preset builders, theme-font splice, and llama.cpp logit-bias helpers";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "sillytavern-settings-overlay";
  };
}
