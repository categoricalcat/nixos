# Shared builder for native-type-stripped Node 26 TypeScript packages,
# unifying tsconfig, shared Effect/node-types wiring, tsc checks, node --test,
# wrapper creation, and exit-2 usage checks.
{
  lib,
  stdenv,
  callPackage,
  makeWrapper,
  nodejs_26,
  typescript,
}:
let
  tsModules = callPackage ./ts-modules.nix { };
  tsLibDir = ../packages/ts-lib;
  tsLibRuntimeFilter = file: file.hasExt "ts" && !(lib.hasSuffix ".test.ts" file.name);
in
{
  pname,
  srcDir ? pname,
  version ? "0.1.0",
  runtimeFiles,
  binaries ? { },
  includeTsLib ? true,
  tsLib ? null,
  extraSrcFiles ? [ ],
  extraNativeBuildInputs ? [ ],
  extraWrapperArgs ? [ ],
  nodeFlags ? [ ],
  testFlags ? [ ],
  testTargets ? "*.test.ts",
  postBuild ? "",
  checkPhase ? null,
  postInstall ? "",
  doInstallCheck ? (binaries != { }),
  installCheckPhase ? null,
  passthru ? { },
  meta ? { },
}:
let
  pkgDir = ../packages + "/${srcDir}";
  tsLibDrv =
    if !includeTsLib then
      null
    else if tsLib != null then
      tsLib
    else
      callPackage tsLibDir { };
  installDir = "$out/lib/${srcDir}";
  wrapperCalls = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (binName: entryFile: ''
      makeWrapper ${lib.getExe nodejs_26} "$out/bin/${binName}" \
        ${lib.concatStringsSep " " (map (flag: "--add-flags ${lib.escapeShellArg flag}") nodeFlags)} \
        ${lib.escapeShellArgs extraWrapperArgs} \
        --add-flags "${installDir}/${entryFile}"
    '') binaries
  );
  defaultInstallCheck = ''
    runHook preInstallCheck
    for bin in ${lib.escapeShellArgs (lib.attrNames binaries)}; do
      rc=0
      "$out/bin/$bin" 2>/dev/null || rc=$?
      [ "$rc" -eq 2 ]
    done
    runHook postInstallCheck
  '';
in
stdenv.mkDerivation {
  inherit
    pname
    version
    doInstallCheck
    ;

  # Filter source files to exclude .nix edits and *.test.ts noise from consumers.
  src = lib.fileset.toSource {
    root = ../packages;
    fileset = lib.fileset.difference (lib.fileset.unions (
      [
        (lib.fileset.fileFilter (file: file.hasExt "ts") pkgDir)
        (pkgDir + "/package.json")
        (pkgDir + "/tsconfig.json")
        (tsLibDir + "/tsconfig")
      ]
      ++ lib.optionals includeTsLib [
        (lib.fileset.fileFilter tsLibRuntimeFilter tsLibDir)
        (tsLibDir + "/package.json")
      ]
      ++ extraSrcFiles
    )) (tsLibDir + "/eslint");
  };
  sourceRoot = "source/${srcDir}";

  strictDeps = true;

  nativeBuildInputs = [
    makeWrapper
    nodejs_26
    typescript
  ]
  ++ extraNativeBuildInputs;

  doCheck = true;

  buildPhase = ''
    runHook preBuild
    ln -sfn ${tsModules.dev} node_modules
    ${lib.optionalString includeTsLib ''
      chmod u+w ..
      ln -sfn ${tsModules.dev} ../node_modules
    ''}
    tsc -p tsconfig.json
    ${postBuild}
    runHook postBuild
  '';

  checkPhase =
    if checkPhase != null then
      checkPhase
    else
      ''
        runHook preCheck
        node ${lib.escapeShellArgs testFlags} --test ${testTargets}
        runHook postCheck
      '';

  installPhase = ''
    runHook preInstall
    install -Dm644 -t "${installDir}" ${lib.escapeShellArgs runtimeFiles}
    ${
      if includeTsLib then
        ''
          ln -s ${tsLibDrv}/lib/ts-lib "$out/lib/ts-lib"
          ln -s ${tsModules.runtime} "$out/lib/node_modules"
        ''
      else
        ''
          ln -s ${tsModules.runtime} "${installDir}/node_modules"
        ''
    }
    ${wrapperCalls}
    ${postInstall}
    runHook postInstall
  '';

  installCheckPhase = if installCheckPhase != null then installCheckPhase else defaultInstallCheck;

  passthru = {
    inherit tsModules;
  }
  // passthru;

  meta = {
    platforms = lib.platforms.linux;
  }
  // meta;
}
