{ lib, callPackage }:
let
  mkTsPackage = callPackage ../../nix/mk-ts-package.nix { };
in
mkTsPackage {
  pname = "sillytavern-tools";
  srcDir = "sillytavern";
  runtimeFiles = [
    "community-preset.check.ts"
    "community-preset.ts"
    "json.ts"
    "logit-bias.check.ts"
    "package.json"
    "preset-build.ts"
    "pt-br-preset.ts"
    "settings-overlay.check.ts"
    "settings-overlay.ts"
    "theme-font.check.ts"
    "theme-font.ts"
  ];
  binaries = {
    sillytavern-settings-overlay = "settings-overlay.ts";
    sillytavern-theme-font = "theme-font.ts";
    sillytavern-community-preset = "community-preset.ts";
    sillytavern-pt-br-preset = "pt-br-preset.ts";
    sillytavern-preset-build = "preset-build.ts";
  };
  extraSrcFiles = [
    ./logit-bias-manifest.json
    ./tsconfig.client.json
    ./tsconfig.plugin.json
  ];
  postBuild = ''
    tsc -p tsconfig.client.json
    tsc -p tsconfig.plugin.json
  '';
  postInstall = ''
    install -Dm644 dist/client/logit-bias-client.js \
      $out/share/sillytavern/logit-bias-client.js
    install -Dm644 dist/plugin/managed-logit-bias.js \
      $out/share/sillytavern/managed-logit-bias.mjs
    install -Dm644 logit-bias-manifest.json \
      $out/share/sillytavern/logit-bias-manifest.json
  '';

  meta = {
    description = "SillyTavern settings overlay, preset builders, theme-font splice, and llama.cpp logit-bias helpers";
    license = lib.licenses.mit;
    mainProgram = "sillytavern-settings-overlay";
  };
}
