{
  lib,
  stdenv,
  callPackage,
  autoPatchelfHook,
  unzip,
  libx11,
  libxcb,
  libxcb-util,
  libxcb-cursor,
  libxkbcommon,
  glib,
  cairo,
  pango,
  fontconfig,
}:
let
  sources = callPackage ../../../nix/sources/generated.nix { };
in
stdenv.mkDerivation {
  pname = "mt-power-drum-kit";
  # Upstream publishes no checksum; trust-on-first-use
  inherit (sources.mt-power-drum-kit) version src;
  # The zip has no top-level folder
  sourceRoot = ".";

  strictDeps = true;

  nativeBuildInputs = [
    autoPatchelfHook
    unzip
  ];

  buildInputs = [
    stdenv.cc.cc.lib
    libx11
    libxcb
    libxcb-util
    libxcb-cursor
    libxkbcommon
    glib
    cairo
    pango
    fontconfig
  ];

  installPhase = ''
    runHook preInstall

    # Strip the aarch64 binary so autoPatchelfHook only processes x86_64-linux
    rm -rf MT-PowerDrumKit.vst3/Contents/aarch64-linux
    mkdir -p "$out/lib/vst3"
    cp -r MT-PowerDrumKit.vst3 "$out/lib/vst3/"

    runHook postInstall
  '';

  meta = {
    description = "Manda Audio MT Power Drum Kit 2 acoustic drum sampler (VST3)";
    homepage = "https://www.powerdrumkit.com";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
  };
}
