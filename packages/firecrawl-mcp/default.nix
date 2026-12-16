{
  lib,
  stdenv,
  callPackage,
  typescript,
  nodejs_26,
  makeWrapper,
}:

let
  # Vendored @types/node + undici-types tree, shared with packages/arr and
  # the devshell (nix/node-types.nix); dev-time types only, nothing is
  # installed at runtime.
  nodeModules = callPackage ../../nix/node-types.nix { };
in
stdenv.mkDerivation {
  pname = "firecrawl-mcp";
  version = "1.6.0";

  # Only the build inputs, so editing default.nix never changes the store hash.
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      (lib.fileset.fileFilter (file: file.hasExt "ts") ./.)
      ./package.json
      ./tsconfig.json
      ../eslint/tsconfig
    ];
  };
  sourceRoot = "source/firecrawl-mcp";

  strictDeps = true;

  nativeBuildInputs = [
    makeWrapper
    nodejs_26
    typescript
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
    node --test *.test.ts
    runHook postCheck
  '';

  # Runtime modules only; the *.test.ts files and test-support.ts stay out.
  installPhase = ''
    runHook preInstall
    install -Dm644 -t $out/lib/firecrawl-mcp \
      cache.ts firecrawl-api.ts firecrawl-mcp.ts guards.ts map.ts scrape.ts \
      search.ts searxng-contract.ts package.json
    # node:sqlite is still experimental in node 24: silence its one-time
    # warning so MCP clients see a clean stderr (stdio JSON-RPC is stdout).
    makeWrapper ${lib.getExe nodejs_26} $out/bin/firecrawl-mcp \
      --add-flags "--disable-warning=ExperimentalWarning" \
      --add-flags "$out/lib/firecrawl-mcp/firecrawl-mcp.ts"
    runHook postInstall
  '';

  meta = {
    description = "Zero-dependency MCP stdio server: 1:1 lossless SearXNG search, self-hosted Firecrawl scrape and map";
    license = lib.licenses.gpl3Only;
    platforms = lib.platforms.linux;
    mainProgram = "firecrawl-mcp";
  };
}
