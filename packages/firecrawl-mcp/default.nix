{
  lib,
  stdenv,
  callPackage,
  typescript,
  nodejs_26,
  makeWrapper,
  postgresql_18,
  importNpmLock,
  util-linux,
  bubblewrap,
  ffmpeg,
  poppler-utils,
  tesseract,
  unrtf,
  whisper-cpp,
}:

let
  # Vendored @types/node + undici-types tree, shared with the other TypeScript
  # packages and the devshell; dev-time types only, nothing is
  # installed at runtime.
  nodeModules = callPackage ../../nix/node-types.nix { };
  parserModules = importNpmLock.buildNodeModules {
    npmRoot = ./.;
    nodejs = nodejs_26;
    derivationArgs.npmFlags = [ "--ignore-scripts" ];
  };
in
stdenv.mkDerivation {
  pname = "firecrawl-mcp";
  inherit (builtins.fromJSON (builtins.readFile ./package.json)) version;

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
  sourceRoot = "source/firecrawl-mcp";

  strictDeps = true;

  nativeBuildInputs = [
    makeWrapper
    nodejs_26
    typescript
    postgresql_18
  ];

  doCheck = true;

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
    export NODE_PATH=${parserModules}/node_modules
    export PGDATA="$TMPDIR/pgdata" PGHOST="$TMPDIR/mcp-test-socket"
    mkdir -m 700 "$PGHOST"
    export FIRECRAWL_QUEUE_SOCKET="$PGHOST" FIRECRAWL_QUEUE_DB=firecrawl-mcp
    export FIRECRAWL_PSQL=${lib.getExe' postgresql_18 "psql"}
    initdb --no-locale -E UTF8 -A trust
    (
      pg_ctl -o "-k $PGHOST -c listen_addresses= -F" -l "$TMPDIR/pg.log" -w start
      trap 'pg_ctl -m immediate -w stop' EXIT
      createuser firecrawl-mcp
      createdb -O firecrawl-mcp firecrawl-mcp
      node --test --test-concurrency=1 *.test.ts
      pg_ctl -m fast -w stop
      trap - EXIT
    )
    runHook postCheck
  '';

  # Runtime modules only; the *.test.ts files and test-support.ts stay out.
  installPhase = ''
    runHook preInstall
    install -Dm644 -t "$out/lib/firecrawl-mcp" \
      cache.ts firecrawl-api.ts firecrawl-mcp.ts guards.ts limits.ts map.ts outcome.ts scrape.ts \
      search.ts searxng-contract.ts mime.ts execution.ts jobs.ts postgres.ts binary.ts extract.ts archive.ts package.json
    ln -s ${parserModules}/node_modules "$out/lib/firecrawl-mcp/node_modules"
    makeWrapper ${lib.getExe nodejs_26} "$out/bin/firecrawl-mcp" \
      --set FIRECRAWL_EXTRACT "$out/lib/firecrawl-mcp/extract.ts" \
      --set FIRECRAWL_SANDBOX ${lib.getExe' bubblewrap "bwrap"} \
      --set FIRECRAWL_PRLIMIT ${lib.getExe' util-linux "prlimit"} \
      --set FIRECRAWL_PROCESSORS ${
        lib.makeBinPath [
          ffmpeg
          poppler-utils
          tesseract
          unrtf
          whisper-cpp
        ]
      } \
      --set FIRECRAWL_PSQL ${lib.getExe' postgresql_18 "psql"} \
      --add-flags "$out/lib/firecrawl-mcp/firecrawl-mcp.ts"
    runHook postInstall
  '';

  meta = {
    description = "PostgreSQL-backed MCP server for SearXNG discovery and Firecrawl retrieval";
    license = lib.licenses.gpl3Only;
    platforms = lib.platforms.linux;
    mainProgram = "firecrawl-mcp";
  };
}
