{
  config,
  lib,
  pkgs,
  theme,
  ...
}:

let
  rgb =
    let
      colors = import ../../../colors.nix { inherit theme; };
    in
    key:
    let
      v = colors.toRgb colors.base.${key};
    in
    "${toString v.r} ${toString v.g} ${toString v.b}";
in
{
  services.homepage-dashboard = {
    # Wrap pkgs.homepage-dashboard without rebuilding Next.js to expose the
    # Stylix wallpaper under /images/wallpaper.webp. server.js is copied rather
    # than symlinked so Node resolves __dirname to $out/share/homepage.
    package =
      pkgs.runCommand "homepage-dashboard-yimoka"
        {
          nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
          meta.mainProgram = "homepage";
        }
        ''
          mkdir -p "$out/bin" "$out/share/homepage/public/images"

          for entry in ${pkgs.homepage-dashboard}/share/homepage/* ${pkgs.homepage-dashboard}/share/homepage/.next; do
            name="$(basename "$entry")"
            case "$name" in
              public | server.js) ;;
              *) ln -s "$entry" "$out/share/homepage/$name" ;;
            esac
          done

          cp ${pkgs.homepage-dashboard}/share/homepage/server.js "$out/share/homepage/server.js"

          for entry in ${pkgs.homepage-dashboard}/share/homepage/public/*; do
            name="$(basename "$entry")"
            if [ "$name" != "images" ]; then
              ln -s "$entry" "$out/share/homepage/public/$name"
            fi
          done

          for entry in ${pkgs.homepage-dashboard}/share/homepage/public/images/*; do
            ln -s "$entry" "$out/share/homepage/public/images/$(basename "$entry")"
          done

          ${lib.getExe' pkgs.libwebp "cwebp"} -quiet -resize 1920 0 -q 92 \
            ${config.stylix.image} \
            -o "$out/share/homepage/public/images/wallpaper.webp"

          makeWrapper ${lib.getExe pkgs.nodejs} "$out/bin/homepage" \
            --set-default PORT 3000 \
            --set-default HOMEPAGE_CONFIG_DIR /var/lib/homepage-dashboard \
            --set-default NIXPKGS_HOMEPAGE_CACHE_DIR /var/cache/homepage-dashboard \
            --add-flags "$out/share/homepage/server.js" \
            --prefix PATH : ${lib.makeBinPath [ pkgs.unixtools.ping ]}
        '';

    settings = {
      theme = "dark";
      color = "slate";
      headerStyle = "boxed";
      cardStyle = "hairline";
      blockStyle = "refined";
      font = "plexData";
      cardBlur = "md";
      background = {
        image = "/images/wallpaper.webp";
        opacity = 65;
      };
    };

    customCSS = ''
      /* Generated from modules/theme.yaml (yimoka). */
      :root,
      html.dark.theme-slate {
        --color-50: ${rgb "base05"};
        --color-100: ${rgb "base05"};
        --color-200: ${rgb "base05"};
        --color-300: ${rgb "base06"};
        --color-400: ${rgb "base04"};
        --color-500: ${rgb "base03"};
        --color-600: ${rgb "base02"};
        --color-700: ${rgb "base01"};
        --color-800: ${rgb "base00"};
        --color-900: ${rgb "base00"};

        --color-logo-start: ${rgb "base0D"};
        --color-logo-stop: ${rgb "base0E"};

        --bg-color: var(--color-800);
        --scrollbar-thumb: rgb(var(--color-600));
        --scrollbar-track: rgb(var(--color-700));

        --yimoka-base: ${rgb "base00"};
        --yimoka-surface: ${rgb "base01"};
        --yimoka-surface-hover: ${rgb "base02"};
        --yimoka-border: ${rgb "base03"};
        --yimoka-text: ${rgb "base05"};
        --yimoka-text-muted: ${rgb "base06"};
        --yimoka-accent: ${rgb "base0D"};
        --yimoka-accent-alt: ${rgb "base0E"};
        --yimoka-green: ${rgb "base0B"};
        --yimoka-red: ${rgb "base08"};
      }

      ${builtins.readFile ./theme.css}
    '';
  };
}
