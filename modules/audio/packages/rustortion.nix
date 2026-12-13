{
  lib,
  stdenv,
  callPackage,
  autoPatchelfHook,
  unzip,
  copyDesktopItems,
  makeDesktopItem,
  alsa-lib,
  libGL,
  wayland,
  libx11,
  libxcursor,
  libxi,
  libxkbcommon,
  pipewire,
}:
let
  sources = callPackage ../../../nix/sources/generated.nix { };
in
assert lib.assertMsg (sources.rustortion-standalone.version == sources.rustortion-plugin.version)
  "rustortion: standalone (${sources.rustortion-standalone.version}) and plugin (${sources.rustortion-plugin.version}) versions must match";
stdenv.mkDerivation {
  pname = "rustortion";
  inherit (sources.rustortion-standalone) version;

  srcs = [
    sources.rustortion-standalone.src
    sources.rustortion-plugin.src
  ];
  # The plugin zip has no top-level folder
  sourceRoot = ".";

  strictDeps = true;

  nativeBuildInputs = [
    autoPatchelfHook
    unzip
    copyDesktopItems
  ];

  buildInputs = [
    alsa-lib
    libx11
    stdenv.cc.cc.lib
  ];

  # dlopen()ed by the GUI and JACK backends; runtimeDependencies would skip the plugin .so files
  appendRunpaths = [
    (lib.makeLibraryPath [
      libGL
      wayland
      libx11
      libxcursor
      libxi
      libxkbcommon
      pipewire.jack
    ])
  ];

  desktopItems = [
    (makeDesktopItem {
      name = "rustortion";
      exec = "rustortion";
      desktopName = "Rustortion";
      comment = "Low latency guitar amp simulator";
      categories = [
        "Audio"
        "AudioVideo"
      ];
    })
  ];

  installPhase = ''
    runHook preInstall

    standalone=rustortion-standalone-x86_64-unknown-linux-gnu
    install -Dm755 "$standalone/rustortion" -t "$out/bin"
    mkdir -p "$out/share/rustortion" "$out/lib/vst3" "$out/lib/clap"
    cp -r "$standalone/impulse_responses" "$standalone/presets" "$out/share/rustortion/"
    cp -r Rustortion.vst3 "$out/lib/vst3/"
    cp Rustortion.clap "$out/lib/clap/"

    runHook postInstall
  '';

  meta = {
    description = "Low latency guitar amp simulator (standalone, VST3, CLAP)";
    homepage = "https://github.com/OpenSauce/rustortion";
    license = lib.licenses.mit;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "rustortion";
  };
}
