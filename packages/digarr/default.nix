{
  lib,
  stdenv,
  bun,
  fetchFromGitHub,
  makeWrapper,
  nodejs_26,
  writableTmpDirAsHomeHook,
  zstd,
}:
let
  fetchBunDeps =
    {
      pname,
      src,
      version,
      hash ? lib.fakeHash,
    }:
    stdenv.mkDerivation {
      pname = "${pname}-bun-deps";
      inherit version src;

      __structuredAttrs = true;
      strictDeps = true;

      impureEnvVars = lib.fetchers.proxyImpureEnvVars ++ [
        "GIT_PROXY_COMMAND"
        "SOCKS_SERVER"
      ];

      nativeBuildInputs = [
        bun
        writableTmpDirAsHomeHook
        zstd
      ];

      dontConfigure = true;

      buildPhase = ''
        runHook preBuild

        export BUN_INSTALL_CACHE_DIR="$(mktemp -d)/bun-cache"
        bun pm fetch --os='*' --cpu='*' --libc='*'
        find "$BUN_INSTALL_CACHE_DIR" -mindepth 2 -maxdepth 3 -type l -delete
        find "$BUN_INSTALL_CACHE_DIR" -mindepth 1 -maxdepth 2 -type d -empty -delete

        mkdir -p "$out"
        LC_ALL=C tar \
          --sort=name \
          --mtime="@$SOURCE_DATE_EPOCH" \
          --owner=0 --group=0 --numeric-owner \
          --pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
          --zstd -cf "$out/bun-cache.tar.zst" \
          -C "$BUN_INSTALL_CACHE_DIR" .

        runHook postBuild
      '';

      outputHash = hash;
      outputHashMode = "recursive";
    };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "digarr";
  version = "2.7.0";

  __structuredAttrs = true;
  strictDeps = true;

  src = fetchFromGitHub {
    owner = "iuliandita";
    repo = "digarr";
    tag = "v${finalAttrs.version}";
    hash = "sha256-PZpw24p3Ycg6mhuLIGR3Ip/7nAJjTaY8/t6fIAgnk7w=";
  };

  bunDeps = fetchBunDeps {
    inherit (finalAttrs) pname version src;
    hash = "sha256-j/Ae1+hWTuNT3Gg0cdi4eE4CqMiNO03GPpQKKDIAzsE=";
  };

  nativeBuildInputs = [
    bun
    makeWrapper
    nodejs_26
    writableTmpDirAsHomeHook
    zstd
  ];

  # 1. Bind strictly to HOST (defaulting to loopback 127.0.0.1) instead of wildcard
  #    0.0.0.0 so Digarr matches yifuwuqi's loopback-only local-ingress posture.
  # 2. Send MediaBrowser Authorization instead of legacy X-Emby-Token for
  #    jellyfin-playlist targets (Jellyfin 12.x rejects X-Emby-Token with 401;
  #    src/core/clients/jellyfin.ts already uses MediaBrowser Token).
  # 3. Disable thinking on OpenAI-compatible (llama.cpp) recommendation requests:
  #    Digarr has no setting for it, and thinking spends the 4096-token cap and
  #    the timeout before any answer is produced.
  # 4. Drop the hardcoded 12s Kubernetes kube-proxy drain sleep on SIGTERM:
  #    single-node systemd has no LB probe cadence to wait out, and digarr
  #    orders after postgresql/lidarr/llama-cpp (serializing their shutdown).
  postPatch = ''
    substituteInPlace src/core/providers/openai-compatible.ts \
      --replace-fail \
        'max_completion_tokens: 4096,' \
        'max_completion_tokens: 4096, chat_template_kwargs: { enable_thinking: false },'
    substituteInPlace src/index.ts \
      --replace-fail \
        'const server = serve({ fetch: app.fetch, port })' \
        "const server = serve({ fetch: app.fetch, hostname: process.env.HOST || '127.0.0.1', port })" \
      --replace-fail \
        '    await sleep(12_000)' \
        ""
    substituteInPlace src/core/targets/jellyfin-family-playlist.ts \
      --replace-fail \
        "headers: { 'X-Emby-Token': apiKey }," \
        'headers: type === "jellyfin-playlist" ? { Authorization: `MediaBrowser Token="''${apiKey}"` } : { "X-Emby-Token": apiKey },'
  '';

  env = {
    NODE_ENV = "production";
    DIGARR_GIT_SHA = "v${finalAttrs.version}";
    DIGARR_CHANNEL = "nixos";
  };

  configurePhase = ''
    runHook preConfigure

    export BUN_INSTALL_CACHE_DIR="$(mktemp -d)"
    tar --zstd --no-same-owner \
      -xf "$bunDeps/bun-cache.tar.zst" \
      -C "$BUN_INSTALL_CACHE_DIR"

    bun install --offline --frozen-lockfile --ignore-scripts
    patchShebangs node_modules

    runHook postConfigure
  '';

  buildPhase = ''
    runHook preBuild
    bun run build
    runHook postBuild
  '';

  doInstallCheck = true;

  installPhase = ''
    runHook preInstall

    share="$out/share/digarr"
    mkdir -p "$share/node_modules/@electric-sql" "$share/dist/api-docs"
    cp -r dist drizzle package.json "$share/"
    cp -r node_modules/@electric-sql/pglite "$share/node_modules/@electric-sql/"
    install -Dm0644 node_modules/redoc/bundles/redoc.standalone.js \
      "$share/dist/api-docs/redoc.standalone.js"

    makeWrapper ${lib.getExe bun} "$out/bin/digarr" \
      --chdir "$share" \
      --set-default NODE_ENV production \
      --set-default DIGARR_GIT_SHA "v${finalAttrs.version}" \
      --set-default DIGARR_CHANNEL nixos \
      --add-flags "$share/dist/server/index.js"

    runHook postInstall
  '';

  installCheckPhase = ''
    runHook preInstallCheck
    test -x "$out/bin/digarr"
    test -s "$out/share/digarr/dist/server/index.js"
    test -s "$out/share/digarr/dist/web/index.html"
    test -s "$out/share/digarr/drizzle/meta/_journal.json"
    test -s "$out/share/digarr/dist/api-docs/redoc.standalone.js"
    runHook postInstallCheck
  '';

  meta = {
    description = "Self-hosted music discovery companion for Lidarr, Jellyfin, and slskd";
    homepage = "https://github.com/iuliandita/digarr";
    changelog = "https://github.com/iuliandita/digarr/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "digarr";
  };
})
