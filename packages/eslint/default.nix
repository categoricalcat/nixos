{
  lib,
  buildNpmPackage,
  fetchNpmDeps,
  makeWrapper,
  nodejs_26,
}:
buildNpmPackage {
  pname = "eslint-env";
  version = "1.0.0";

  nodejs = nodejs_26;

  # Update dependencies (from the devshell; commit first so the flake's git
  # filter sees the files):
  #   nix-update --flake --version=skip --generate-lockfile eslint-env
  # typescript-eslint's peer range is >=4.8.4 <6.1.0, so the parser stays on
  # TypeScript 6.0 (TS 7 does not parse for this linter). jiti loads
  # eslint.config.ts. The repo's type gate remains nixpkgs' typescript at
  # each package's build; this derivation typechecks only its own config.

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./package.json
      ./package-lock.json
      ./eslint.config.ts
      ./tsconfig
      ./tsconfig.json
    ];
  };

  # npmDeps sees only the manifest and the lockfile, so editing the config
  # never invalidates the dependency hash.
  npmDeps = fetchNpmDeps {
    name = "eslint-env-npm-deps";
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [
        ./package.json
        ./package-lock.json
      ];
    };
    hash = "sha256-njn0mzksos8rwI8h7WIxoCVlzRq2/FLday60FwSy0Jo=";
  };

  # No build script; node_modules is produced by npmConfigHook.
  dontNpmBuild = true;
  # All dependencies are the shipped tool — nothing to prune away.
  dontNpmPrune = true;

  doCheck = true;

  nativeBuildInputs = [ makeWrapper ];

  checkPhase = ''
    runHook preCheck
    node_modules/.bin/tsc -p tsconfig.json --noEmit
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib/eslint-env
    cp -a node_modules $out/lib/eslint-env/
    # The config must sit at the package root next to node_modules: its
    # plugin imports resolve relative to its own directory. ESLint loads the
    # TypeScript config through jiti (eslint's peer).
    install -Dm644 eslint.config.ts $out/lib/eslint-env/eslint.config.ts
    install -Dm644 tsconfig.json $out/lib/eslint-env/tsconfig.json
    cp -r tsconfig $out/lib/eslint-env/
    makeWrapper ${lib.getExe nodejs_26} $out/bin/eslint \
      --add-flags "$out/lib/eslint-env/node_modules/eslint/bin/eslint.js" \
      --add-flags "--config $out/lib/eslint-env/eslint.config.ts"
    runHook postInstall
  '';

  meta = {
    description = "Repo-wide ESLint for JavaScript and TypeScript (perfectionist, sonarjs, stylistic, unicorn, typescript-eslint)";
    platforms = lib.platforms.linux;
    mainProgram = "eslint";
  };
}
