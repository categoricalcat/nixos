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
  prlimit = lib.getExe' util-linux "prlimit";
  processors = lib.makeBinPath [
    ffmpeg
    poppler-utils
    tesseract
    unrtf
    whisper-cpp
  ];
  parserModules = importNpmLock.buildNodeModules {
    npmRoot = ./.;
    nodejs = nodejs_26;
    derivationArgs.npmFlags = [ "--ignore-scripts" ];
  };
in
mkTsPackage {
  pname = "firecrawl-mcp";
  inherit (builtins.fromJSON (builtins.readFile ./package.json)) version;

  extraNativeBuildInputs = [
    postgresql_18
    util-linux
    ffmpeg
    poppler-utils
    tesseract
    unrtf
  ];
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
    prlimit
    "--set"
    "FIRECRAWL_PROCESSORS"
    processors
  ];

  checkPhase = ''
    runHook preCheck
    export NODE_PATH=${parserModules}/node_modules
    export FIRECRAWL_EXTRACT="$PWD/extract.ts"
    export FIRECRAWL_PRLIMIT=${prlimit}
    export FIRECRAWL_PROCESSORS=${processors}
    export PGDATA="$TMPDIR/pgdata" PGHOST="$TMPDIR/mcp-test-socket"
    mkdir -m 700 "$PGHOST"
    export FIRECRAWL_QUEUE_SOCKET="$PGHOST" FIRECRAWL_QUEUE_DB=firecrawl-mcp
    initdb -U postgres --no-locale -E UTF8 -A trust >/dev/null
    (
      pg_ctl -o "-k $PGHOST -c listen_addresses= -F" -l "$TMPDIR/pg.log" -w start
      trap 'pg_ctl -m immediate -w stop' EXIT
      psql -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
        CREATE ROLE "firecrawl-mcp-owner" NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT LOGIN;
        CREATE ROLE "firecrawl-mcp" NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT LOGIN;
        CREATE ROLE yi SUPERUSER LOGIN;
        CREATE DATABASE "firecrawl-mcp" OWNER "firecrawl-mcp-owner";
    SQL
      FIRECRAWL_QUEUE_USER=firecrawl-mcp-owner FIRECRAWL_QUEUE_RUNTIME_ROLE=firecrawl-mcp \
        node firecrawl-mcp.ts --migrate >/dev/null
      export FIRECRAWL_QUEUE_USER=firecrawl-mcp
      export FIRECRAWL_QUEUE_RUNTIME_ROLE=firecrawl-mcp
      export FIRECRAWL_PG_TEST_ADMIN=postgres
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
    node --input-type=module -e "await import('$out/lib/firecrawl-mcp/postgres.ts')"
    runHook postInstallCheck
  '';

  meta = {
    description = "PostgreSQL-backed MCP server for SearXNG discovery and Firecrawl retrieval";
    license = lib.licenses.gpl3Only;
    mainProgram = "firecrawl-mcp";
  };
}
