# Pruned Effect 4 runtime and type declarations shared by TypeScript packages:
# strips raw sources, source maps, agent docs, and unimported subpath modules
# so only the core barrel and statically reachable runtime dirs remain.
{
  lib,
  stdenv,
  callPackage,
}:
let
  generated = callPackage ./sources/generated.nix { };
in
stdenv.mkDerivation {
  pname = "effect";
  inherit (generated.effect) version;
  strictDeps = true;
  dontUnpack = true;
  dontBuild = true;
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    root=$(tar -tf ${generated.effect.src} | cut -d/ -f1 | sort -u)
    tar -xf ${generated.effect.src}
    rm -rf \
      "$root/ai-docs" \
      "$root/src" \
      "$root/AGENTS.md" \
      "$root/CLAUDE.md" \
      "$root/dist/ai" \
      "$root/dist/chat" \
      "$root/dist/cli" \
      "$root/dist/cluster" \
      "$root/dist/devtools" \
      "$root/dist/eventlog" \
      "$root/dist/http-api" \
      "$root/dist/jose" \
      "$root/dist/observability" \
      "$root/dist/process" \
      "$root/dist/protobuf" \
      "$root/dist/rpc" \
      "$root/dist/testing" \
      "$root/dist/ui" \
      "$root/dist/workers" \
      "$root/dist/workflow"
    find "$root" -name '*.map' -delete
    mkdir -p "$out/node_modules"
    mv "$root" "$out/node_modules/effect"
    runHook postInstall
  '';

  meta = {
    description = "Pruned Effect 4 runtime and type declarations";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
