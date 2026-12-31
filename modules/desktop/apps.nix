{ pkgs, inputs, ... }:

let
  shot = import ../../packages/shot.nix { inherit pkgs; };
  fluxer = pkgs.callPackage ../../packages/fluxer { };

  # nixos-unstable-small advances before Hydra caches source-built browsers;
  # take librewolf from the full channel's Hydra-built release instead of
  # compiling it on every lock bump. `with pkgs` below resolves this binding.
  librewolf = inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}.librewolf;
in
{
  environment.systemPackages = with pkgs; [
    shot
    librewolf

    vscode-fhs
    code-cursor-fhs
    antigravity-cli
    antigravity
    antigravity-fhs
    chatgpt
    onlyoffice-desktopeditors
    discord
    vesktop
    fluxer
    osmium
    stoat-desktop

    kdePackages.kdenlive
    kdePackages.dolphin
    kdePackages.ffmpegthumbs
    kdePackages.kdegraphics-thumbnailers
    kdePackages.kimageformats
    kdePackages.kio-extras
    # davinci-resolve
    high-tide
    dbeaver-bin
    github-desktop

    wl-clipboard
    kooha
    qbittorrent

    bitwarden-desktop
    prismlauncher
    gimp
    file-roller
    xarchiver
    unar
    qdirstat
    czkawka
    zed-editor
    gnome-calculator
    libqalculate

    vial
    obsidian
    mangohud
    multiviewer-for-f1
    (symlinkJoin {
      name = "jellyfin-media-player";
      paths = [ jellyfin-media-player ];
      buildInputs = [ makeWrapper ];
      postBuild = ''
        wrapProgram $out/bin/jellyfin-desktop \
          --set QT_QPA_PLATFORM xcb
      '';
    })
    scrcpy
    (wrapOBS {
      plugins = [
        obs-studio-plugins.obs-vkcapture
        obs-studio-plugins.obs-vaapi
        obs-studio-plugins.obs-gstreamer
      ];
    })
    obs-studio-plugins.obs-vkcapture
    feishin
    jellyflix
    jellytui
    constrict
  ];

  # chatgpt ships its plugin-cache cleanup rule here; NixOS does not link it by default.
  environment.pathsToLink = [ "/share/user-tmpfiles.d" ];

  services.udev.packages = [
    (pkgs.writeTextFile {
      name = "vial-udev-rules";
      destination = "/etc/udev/rules.d/59-vial.rules";
      text = ''
        KERNEL=="hidraw*", SUBSYSTEM=="hidraw", ATTRS{serial}=="*vial:f64c2b3c*", MODE="0660", GROUP="users", TAG+="uaccess", TAG+="udev-acl"
      '';
    })
  ];

  systemd.user.tmpfiles.rules = [
    "d %h/.cache/high-tide 0755 - - -"
    "d %h/.cache/high-tide/images 0755 - - -"
    "d %h/.cache/high-tide/music 0755 - - -"
  ];
}
