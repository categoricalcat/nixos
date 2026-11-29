{
  lib,
  stdenv,
  bash,
  coreutils,
  diffutils,
  formats,
  jq,
  makeWrapper,
  python3,
  shellcheck,
}:

let
  jsonFormat = formats.json { };

  arrTestTargets = jsonFormat.generate "arr-reconcile-test-targets.json" {
    prowlarrUrl = "http://127.0.0.1:24696";
    prowlarrDomain = "prowlarr.example.invalid";
    flaresolverrUrl = "http://127.0.0.1:24191/";
    torrentIndexer = {
      name = "Torrent-Indexer BR";
      definitionName = "torrent-indexer";
    };
    qbittorrent = {
      host = "127.0.0.1";
      port = 24080;
      useSsl = false;
      urlBase = "";
    };
    apps = {
      radarr = {
        url = "http://127.0.0.1:24878";
        apiVersion = "v3";
        rootFolder = "/persist/media/movies";
      };
      sonarr = {
        url = "http://127.0.0.1:24989";
        apiVersion = "v3";
        rootFolder = "/persist/media/tv";
      };
      readarr = {
        url = "http://127.0.0.1:24787";
        apiVersion = "v1";
        rootFolder = "/persist/media/books";
      };
      lidarr = {
        url = "http://10.42.0.2:24686";
        apiVersion = "v1";
        rootFolder = "/persist/media/music";
        categoryField = "musicCategory";
        category = "music";
      };
    };
  };

  seerrTestTargets = jsonFormat.generate "seerr-settings-overlay-test-targets.json" {
    radarr = {
      hostname = "127.0.0.1";
      port = 24878;
      useSsl = false;
      baseUrl = "";
    };
    sonarr = {
      hostname = "127.0.0.1";
      port = 24989;
      useSsl = false;
      baseUrl = "";
    };
    jellyfin = {
      ip = "127.0.0.1";
      port = 24096;
      useSsl = false;
      urlBase = "";
    };
  };
in
stdenv.mkDerivation {
  pname = "arr";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./arr-reconcile.py
      ./arr-reconcile-test.py
      ./seerr-settings-overlay.sh
      ./seerr-settings-overlay-test.sh
    ];
  };

  strictDeps = true;

  nativeBuildInputs = [ makeWrapper ];
  buildInputs = [ bash ];
  nativeCheckInputs = [ shellcheck ];
  nativeInstallCheckInputs = [
    diffutils
    jq
    python3
  ];

  doCheck = true;
  doInstallCheck = true;
  dontBuild = true;

  checkPhase = ''
    runHook preCheck
    shellcheck seerr-settings-overlay.sh seerr-settings-overlay-test.sh
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall

    install -Dm644 arr-reconcile.py "$out/share/arr/arr-reconcile.py"
    makeWrapper ${lib.getExe python3} "$out/bin/arr-reconcile" \
      --add-flags "$out/share/arr/arr-reconcile.py"

    install -Dm755 seerr-settings-overlay.sh "$out/bin/seerr-settings-overlay"
    wrapProgram "$out/bin/seerr-settings-overlay" \
      --prefix PATH : ${
        lib.makeBinPath [
          coreutils
          jq
        ]
      }

    runHook postInstall
  '';

  installCheckPhase = ''
    runHook preInstallCheck
    python3 arr-reconcile-test.py "$out/share/arr/arr-reconcile.py" ${arrTestTargets}
    bash seerr-settings-overlay-test.sh "$out/bin/seerr-settings-overlay" ${seerrTestTargets}
    runHook postInstallCheck
  '';

  meta = {
    description = "Declarative Servarr API reconciler and Seerr loopback settings overlay";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "arr-reconcile";
  };
}
