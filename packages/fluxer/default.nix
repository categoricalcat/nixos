{
  lib,
  stdenv,
  callPackage,
  makeDesktopItem,
  copyDesktopItems,
  bash,
  appimage-run,
}:

let
  sources = callPackage ../../nix/sources.nix { };
  inherit (sources.fluxer) version;
  appimage = sources.fluxer.src;
in
stdenv.mkDerivation {
  pname = "fluxer";
  inherit version;

  strictDeps = true;

  nativeBuildInputs = [
    copyDesktopItems
  ];

  buildInputs = [
    bash
  ];

  desktopItems = [
    (makeDesktopItem {
      name = "app.fluxer.FluxerDesktop";
      desktopName = "Fluxer";
      exec = "fluxer %U";
      icon = "fluxer";
      terminal = false;
      type = "Application";
      startupWMClass = "app.fluxer.FluxerDesktop";
      genericName = "Instant Messenger";
      comment = "Instant messaging and VoIP application";
      keywords = [
        "chat"
        "im"
        "messaging"
        "messenger"
        "voip"
        "voice"
        "video"
        "call"
      ];
      categories = [
        "Network"
        "InstantMessaging"
        "Chat"
      ];
      startupNotify = true;
      mimeTypes = [ "x-scheme-handler/fluxer" ];
      actions = {
        open-settings = {
          name = "Open Settings";
          exec = "fluxer --fluxer-task=open-settings %U";
        };
        new-dm = {
          name = "New Direct Message";
          exec = "fluxer --fluxer-task=new-dm %U";
        };
      };
      extraConfig = {
        SingleMainWindow = "true";
        "X-GNOME-UsesNotifications" = "true";
      };
    })
  ];

  dontUnpack = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    mkdir -p $out/bin $out/share/icons/hicolor/1024x1024/apps

    # appimage-run executes non-executable store files directly; reference the
    # fetched AppImage instead of duplicating ~100+ MiB into $out.
    substitute ${./fluxer-launcher.sh} $out/bin/fluxer \
      --subst-var-by appimageRun ${lib.getExe appimage-run} \
      --subst-var-by pinnedAppImage ${appimage}
    chmod +x $out/bin/fluxer

    cp ${./fluxer.png} $out/share/icons/hicolor/1024x1024/apps/fluxer.png

    runHook postInstall
  '';

  postFixup = ''
    ln -s $out/share/applications/app.fluxer.FluxerDesktop.desktop \
      $out/share/applications/fluxer.desktop
  '';

  meta = {
    description = "Instant messaging and VoIP application";
    homepage = "https://fluxer.app";
    license = [
      lib.licenses.agpl3Plus
      lib.licenses.cc-by-sa-40
    ];
    mainProgram = "fluxer";
    platforms = [ "x86_64-linux" ];
  };
}
