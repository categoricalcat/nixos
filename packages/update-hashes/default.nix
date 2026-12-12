{
  lib,
  stdenv,
  fetchurl,
  makeWrapper,
  nodejs_26,
  typescript,
}:

let
  # Vendored @types/node + undici-types tree, shared with packages/firecrawl-mcp,
  # packages/arr, and the devshell (nix/node-types.nix); dev-time types only.
  nodeModules = import ../../nix/node-types.nix {
    inherit
      fetchurl
      stdenv
      ;
  };
in
stdenv.mkDerivation {
  pname = "update-hashes";
  version = "0.1.0";

  # Only the build inputs, so editing default.nix never changes the store hash.
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      (lib.fileset.fileFilter (file: file.hasExt "ts") ./.)
      ./package.json
      ./tsconfig.json
    ];
  };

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

  # Runtime modules only; *.test.ts stays out of the installed closure.
  installPhase = ''
    runHook preInstall
    install -Dm644 -t $out/lib/update-hashes \
      coverage.ts github-handlers.ts handlers.ts nix-fod.ts nix-lexer.ts package.json \
      rewrite.ts semver.ts targets.ts update-hashes.ts upstreams.ts
    # Keep host Lix/nix and gh on PATH; only pin nodejs_26 for eslint-env's npm.
    makeWrapper ${lib.getExe nodejs_26} $out/bin/update-hashes \
      --add-flags "$out/lib/update-hashes/update-hashes.ts" \
      --prefix PATH : ${lib.makeBinPath [ nodejs_26 ]}
    runHook postInstall
  '';

  installCheckPhase = ''
    runHook preInstallCheck
    "$out/bin/update-hashes" --list >/dev/null
    runHook postInstallCheck
  '';

  meta = {
    description = "Unified updater and coverage guard for all pinned hashes in this flake";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "update-hashes";
  };
}
