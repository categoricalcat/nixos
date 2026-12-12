{
  lib,
  stdenv,
  callPackage,
  makeWrapper,
  writeShellApplication,
  python3,
  libvorbis,
  libogg,
  ty,
}:

let
  sources = callPackage ../../nix/sources/generated.nix { };

  fsb5 = python3.pkgs.buildPythonPackage {
    pname = "fsb5";
    inherit (sources.fsb5) version src;
    pyproject = true;
    build-system = [ python3.pkgs.setuptools ];
    postPatch = ''
      substituteInPlace fsb5/vorbis.py \
        --replace-fail "load_lib('vorbis')" "ctypes.CDLL('${libvorbis}/lib/libvorbis.so')" \
        --replace-fail "load_lib('vorbisenc', 'vorbis')" "ctypes.CDLL('${libvorbis}/lib/libvorbisenc.so')" \
        --replace-fail "load_lib('ogg')" "ctypes.CDLL('${libogg}/lib/libogg.so')"
    '';
    doCheck = false;
  };

  tpk_ar = python3.pkgs.buildPythonPackage {
    pname = "tpk_ar";
    inherit (sources.tpk_ar) version src;
    pyproject = true;
    build-system = [ python3.pkgs.setuptools ];
    doCheck = false;
  };

  unitypy = python3.pkgs.buildPythonPackage {
    pname = "unitypy";
    version = builtins.elemAt (lib.splitString "-" (baseNameOf sources.unitypy.version)) 1;
    format = "wheel";
    inherit (sources.unitypy) src;
    dontCheckRuntimeDeps = true;
    dependencies = [
      python3.pkgs.lz4
      python3.pkgs.brotli
      python3.pkgs.fsspec
      python3.pkgs.attrs
      python3.pkgs.pillow
      tpk_ar
    ];
    doCheck = false;
  };

  pythonEnv = python3.withPackages (_ps: [
    fsb5
    tpk_ar
    unitypy
  ]);
in
stdenv.mkDerivation {
  pname = "zero-parades";
  version = "0.1.0";

  src = ./src;

  strictDeps = true;

  doCheck = true;

  nativeBuildInputs = [
    makeWrapper
    ty
  ];

  # ty resolves UnityPy and fsb5 from this interpreter, not from a bare python.
  checkPhase = ''
    runHook preCheck
    ty check --python ${lib.getExe pythonEnv} extract_dialogue.py player_server.py
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p $out/bin $out/share/zero-parades
    cp -r * $out/share/zero-parades/

    # 1. zero-parades-extract
    makeWrapper ${lib.getExe pythonEnv} $out/bin/zero-parades-extract \
      --add-flags "$out/share/zero-parades/extract_dialogue.py"

    # 2. zero-parades-play
    makeWrapper ${lib.getExe pythonEnv} $out/bin/zero-parades-play \
      --add-flags "$out/share/zero-parades/player_server.py"

    # 3. zero-parades (dispatcher)
    substitute ${
      lib.getExe (writeShellApplication {
        name = "zero-parades";
        text = ''
          cmd="''${1:-}"
          if [ "$cmd" = "extract" ]; then
            shift
            exec "@out@/bin/zero-parades-extract" "$@"
          elif [ "$cmd" = "play" ] || [ "$cmd" = "player" ]; then
            shift
            exec "@out@/bin/zero-parades-play" "$@"
          else
            echo "Zero Parades Toolset"
            echo "Usage:"
            echo "  zero-parades extract [options]   Extract dialogue lines to CSV/JSON"
            echo "  zero-parades play [options]      Launch interactive voiceover web player"
            echo ""
            echo "Commands:"
            echo "  extract    Run dialogue extractor"
            echo "  play       Start player server and open browser"
            echo ""
            echo "Run 'zero-parades <command> --help' for command-specific options."
            exit 1
          fi
        '';
      })
    } $out/bin/zero-parades --subst-var out
    chmod +x $out/bin/zero-parades

    runHook postInstall
  '';

  meta = {
    description = "Dialogue extractor and on-demand voiceover web player for Zero Parades: For Dead Spies";
    platforms = lib.platforms.linux;
    mainProgram = "zero-parades";
  };
}
