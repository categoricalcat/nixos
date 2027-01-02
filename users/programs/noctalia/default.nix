{
  inputs,
  pkgs,
  lib,
  config,
  osConfig,
  theme,
  ...
}:

let
  c = name: "#${theme.${name}}";
  dmsTheme = (import ../dms/theme.nix { inherit theme; }).dark;
  dmsSettings = builtins.fromJSON (builtins.readFile ../dms/settings.json);
  dmsBar = lib.head dmsSettings.barConfigs;
  dmsShapeScale = (dmsSettings.radiusStrength or 50) / 50.0;
  cornerRadiusScale = (4.0 / 3.0) * dmsShapeScale;
  edgeName = idx: lib.elemAt [ "top" "bottom" "left" "right" ] idx;

  timeFmt =
    (if (dmsSettings.clockFormat or "24h") == "12h" then "%-I:%M" else "%H:%M")
    + lib.optionalString (dmsSettings.showSeconds or false) ":%S"
    + lib.optionalString ((dmsSettings.clockFormat or "24h") == "12h") " %p";
  dateFmt =
    let
      raw = dmsSettings.clockDateFormat or "";
    in
    if raw == "" then
      "%A, %x"
    else
      builtins.replaceStrings
        [
          "dddd"
          "ddd"
          "dd"
          "d"
          "MMMM"
          "MMM"
          "MM"
          "yyyy"
        ]
        [
          "%A"
          "%a"
          "%d"
          "%-d"
          "%B"
          "%b"
          "%m"
          "%Y"
        ]
        raw;

  barConfig = import ./bar.nix {
    inherit
      lib
      dmsSettings
      dmsBar
      dmsShapeScale
      edgeName
      timeFmt
      dateFmt
      ;
    inherit (config.host) barScreenPreferences;
  };

  dmsBridge = import ./dms-bridge.nix {
    inherit
      lib
      dmsSettings
      dmsBar
      dmsTheme
      cornerRadiusScale
      edgeName
      timeFmt
      dateFmt
      ;
    inherit (barConfig) dmsEdgeSpacing;
    inherit (config.desktop) animation;
    fontFamily = (import ../../../modules/theme-assets.nix { inherit pkgs; }).fonts.sansSerif.name;
    inherit (config.stylix) polarity;
    wallpaperPath = "${config.stylix.image}";
  };

  baseNoctalia = inputs.noctalia.packages.${pkgs.stdenv.hostPlatform.system}.default;
in
{
  imports = [
    inputs.noctalia.homeModules.default
    inputs.luciole.homeModules.default
  ];

  config = {
    # Nix sets every theme-derived Noctalia key and custom v2 palette directly.
    stylix.targets.noctalia.enable = false;

    systemd.user.services.noctalia.Service.Environment = [
      "XDG_DATA_DIRS=/etc/profiles/per-user/${config.home.username}/share:/run/current-system/sw/share"
    ];

    programs.luciole = {
      enable = true;
      inherit (osConfig.programs.luciole) package;
      settings = {
        schema_version = 1;
        browser = {
          color_scheme = "auto";
          corner_radius_scale = cornerRadiusScale;
          reduce_animations = !config.desktop.animation.enabled;
        };
      };
    };

    programs.noctalia = {
      enable = true;
      systemd.enable = true;

      # Patch libheif into .noctalia-wrapped's DT_RUNPATH so dlopen("libheif.so.1")
      # decodes HEIC/HEIF/AVIF without rebuilding C++ or leaking LD_LIBRARY_PATH.
      package =
        pkgs.runCommand "${baseNoctalia.name}-heif"
          {
            nativeBuildInputs = [ pkgs.patchelf ];
            inherit (baseNoctalia) meta;
          }
          ''
            mkdir -p "$out/bin"
            ln -s ${baseNoctalia}/libexec ${baseNoctalia}/share "$out/"
            cp ${baseNoctalia}/bin/.noctalia-wrapped "$out/bin/.noctalia-wrapped"
            chmod u+w "$out/bin/.noctalia-wrapped"
            patchelf --add-rpath ${lib.makeLibraryPath [ pkgs.libheif ]} "$out/bin/.noctalia-wrapped"
            substitute ${baseNoctalia}/bin/noctalia "$out/bin/noctalia" \
              --replace-fail "${baseNoctalia}/bin/.noctalia-wrapped" "$out/bin/.noctalia-wrapped"
            chmod +x "$out/bin/noctalia"
          '';

      extraPackages = [
        pkgs.bitwarden-cli
        pkgs.coreutils
        pkgs.curl
        pkgs.ddcutil
        pkgs.dconf
        pkgs.evtest
        pkgs.fontconfig
        pkgs.git
        pkgs.glib
        pkgs.gpu-screen-recorder
        pkgs.imagemagick
        pkgs.mpv
        pkgs.mpvpaper
        (pkgs.python3.withPackages (ps: [
          ps.numpy
          ps.onnxruntime
          ps.pillow
        ]))
        pkgs.slurp
        pkgs.systemd
        pkgs.wl-clipboard
        pkgs.wtype
      ]
      ++ lib.optional (config.programs.umbriel.enable or false) config.programs.umbriel.package;

      # DMS owns layout, geometry, and shell/theme behavior; config.toml holds Noctalia-only keys.
      settings = lib.mapAttrsRecursive (_: lib.mkDefault) (
        lib.recursiveUpdate (fromTOML (builtins.readFile ./config.toml)) (
          dmsBridge
          // {
            inherit (barConfig) bar widget;
            plugins = {
              auto_update = "none";
              source = [
                {
                  name = "official";
                  kind = "path";
                  location = "${inputs.noctalia-plugins}";
                  enabled = true;
                }
                {
                  name = "community";
                  kind = "git";
                  location = "https://github.com/noctalia-dev/community-plugins";
                  enabled = true;
                }
              ];
              enabled = [
                "noctalia/bitwarden"
                "noctalia/bongocat"
                "noctalia/kaomoji"
                "noctalia/mpvpaper"
                "noctalia/notes"
                "noctalia/screen_recorder"
                "noctalia/timer"
                "noctalia/translator"
                "noctalia/wallhaven"
                "noctalia/wallpaper_depth"
                "noctalia/world_clock"
                "tranzem/media-lyrics"
              ]
              ++ lib.optionals (config.programs.umbriel.enable or false) [
                "noctalia/umbriel-companion"
                "barrulus/umbriel-shaders"
              ];
            };
          }
        )
      );

      customPalettes.yimoka = import ./palette.nix { inherit dmsTheme c; };
    };
  };
}
