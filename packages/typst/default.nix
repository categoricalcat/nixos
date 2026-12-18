{
  lib,
  stdenv,
  bash,
  coreutils,
  gnugrep,
  makeWrapper,
  maple-mono,
  noto-fonts-color-emoji,
  pandoc,
  poppler-utils,
  shellcheck,
  typst,
  writeText,
}:

let
  theme = import ../../modules/theme.nix;

  colorsTyp = writeText "colors.typ" (
    lib.concatStrings (
      lib.mapAttrsToList (
        name: hex:
        lib.optionalString (lib.hasPrefix "base" name) ''
          #let ${name} = rgb("#${hex}")
        ''
      ) theme
    )
  );

in
stdenv.mkDerivation {
  pname = "typst-render";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./lib.typ
      ./pandoc.tmpl
      ./render.sh
      ./test.sh
      ./typst.toml
    ];
  };

  strictDeps = true;

  nativeBuildInputs = [ makeWrapper ];
  buildInputs = [ bash ];
  nativeCheckInputs = [ shellcheck ];
  nativeInstallCheckInputs = [
    gnugrep
    poppler-utils
  ];

  doCheck = true;
  doInstallCheck = true;
  dontBuild = true;

  checkPhase = ''
    runHook preCheck
    shellcheck render.sh test.sh
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall

    pkgDir="$out/share/typst/packages/local/yimoka/0.1.0"
    install -Dm644 typst.toml "$pkgDir/typst.toml"
    install -Dm644 lib.typ "$pkgDir/lib.typ"
    install -Dm644 ${colorsTyp} "$pkgDir/colors.typ"
    install -Dm644 pandoc.tmpl "$out/share/typst/pandoc.typ"

    mkdir -p "$out/bin"
    substitute render.sh "$out/bin/typst-render" \
      --subst-var-by fontPaths "${maple-mono.NF-CN-unhinted}/share/fonts:${noto-fonts-color-emoji}/share/fonts" \
      --subst-var-by packagePath "$out/share/typst/packages" \
      --subst-var-by pandocTemplate "$out/share/typst/pandoc.typ"
    chmod +x "$out/bin/typst-render"

    wrapProgram "$out/bin/typst-render" \
      --prefix PATH : ${
        lib.makeBinPath [
          coreutils
          gnugrep
          pandoc
          typst
        ]
      }

    runHook postInstall
  '';

  installCheckPhase = ''
    runHook preInstallCheck
    bash test.sh "$out/bin/typst-render"
    runHook postInstallCheck
  '';

  meta = {
    description = "Markdown and Typst to PDF renderer styled with Maple Mono NF CN and the Yimoka palette";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "typst-render";
  };
}
