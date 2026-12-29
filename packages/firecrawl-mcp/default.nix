{
  lib,
  callPackage,
  nodejs_26,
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
  mkTsPackage = callPackage ../../nix/mk-ts-package.nix { };
  psql = lib.getExe' postgresql_18 "psql";
  parserModules = importNpmLock.buildNodeModules {
    npmRoot = ./.;
    nodejs = nodejs_26;
    derivationArgs.npmFlags = [ "--ignore-scripts" ];
  };
in
mkTsPackage {
  pname = "firecrawl-mcp";
  inherit (builtins.fromJSON (builtins.readFile ./package.json)) version;

  extraNativeBuildInputs = [ postgresql_18 ];
  runtimeFiles = [
    "archive.ts"
    "binary.ts"
    "cache.ts"
    "execution.ts"
    "extract.ts"
    "firecrawl-api.ts"
    "firecrawl-mcp.ts"
    "jobs.ts"
    "limits.ts"
    "map.ts"
    "mime.ts"
    "package.json"
    "postgres.ts"
    "scrape.ts"
    "search.ts"
    "searxng-contract.ts"
  ];
  binaries.firecrawl-mcp = "firecrawl-mcp.ts";
  extraWrapperArgs = [
    "--set"
    "FIRECRAWL_EXTRACT"
    "${placeholder "out"}/lib/firecrawl-mcp/extract.ts"
    "--set"
    "FIRECRAWL_SANDBOX"
    (lib.getExe' bubblewrap "bwrap")
    "--set"
    "FIRECRAWL_PRLIMIT"
    (lib.getExe' util-linux "prlimit")
    "--set"
    "FIRECRAWL_PROCESSORS"
    (lib.makeBinPath [
      ffmpeg
      poppler-utils
      tesseract
      unrtf
      whisper-cpp
    ])
    "--set"
    "FIRECRAWL_PSQL"
    psql
  ];

  checkPhase = ''
    runHook preCheck
    export NODE_PATH=${parserModules}/node_modules
    export PGDATA="$TMPDIR/pgdata" PGHOST="$TMPDIR/mcp-test-socket"
    mkdir -m 700 "$PGHOST"
    export FIRECRAWL_QUEUE_SOCKET="$PGHOST" FIRECRAWL_QUEUE_DB=firecrawl-mcp
    export FIRECRAWL_PSQL=${psql}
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

  postInstall = ''
    ln -s ${parserModules}/node_modules "$out/lib/firecrawl-mcp/node_modules"
  '';

  # The server reads JSON-RPC on stdin and exits successfully on EOF.
  installCheckPhase = ''
    runHook preInstallCheck
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"ping"}' |
      "$out/bin/firecrawl-mcp" | grep -F '"result":{}'
    node --max-old-space-size=384 --input-type=module -e "await import('$out/lib/firecrawl-mcp/extract.ts')"
    runHook postInstallCheck
  '';

  meta = {
    description = "PostgreSQL-backed MCP server for SearXNG discovery and Firecrawl retrieval";
    license = lib.licenses.gpl3Only;
    mainProgram = "firecrawl-mcp";
  };
}
