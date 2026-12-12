# Vendored npm @types/node + undici-types tree shared by the TypeScript
# packages (packages/firecrawl-mcp, packages/arr) and the devshell: one
# node_modules-shaped derivation so tsc and tsserver resolve Node globals
# without any npm install at build or dev time.
{
  stdenv,
  fetchurl,
}:
let
  generated = import ./sources/generated.nix {
    inherit fetchurl;
    fetchgit = null;
    fetchFromGitHub = null;
    dockerTools = null;
  };
in
# Unpack a vendored npm tarball into a shared node_modules tree for the
# Nix builds and the devshell (so tsserver resolves @types/node in-editor).
# The tarball's single root dir is not stable across releases (e.g. "node
# v24.19"), so extract whatever it is. cut+sort drain the listing fully;
# head would SIGPIPE tar into a spurious build failure.
stdenv.mkDerivation {
  pname = "node-types";
  inherit (generated.node-types) version;
  strictDeps = true;
  dontUnpack = true;
  dontBuild = true;
  dontFixup = true;
  installPhase = ''
    runHook preInstall
    npmUnpack() {
      local dest="$1" tarball="$2" root
      root=$(tar -tf "$tarball" | cut -d/ -f1 | sort -u)
      tar -xf "$tarball"
      mv "$root" "$dest"
    }
    # Nested one level deep: tsc realpaths the node_modules symlink, then
    # resolves undici-types by walking ancestors of the real store path —
    # which only finds a dir literally named node_modules at the store root.
    mkdir -p "$out/node_modules/@types"
    npmUnpack "$out/node_modules/@types/node" ${generated.node-types.src}
    npmUnpack "$out/node_modules/undici-types" ${generated.undici-types.src}
    runHook postInstall
  '';
}
