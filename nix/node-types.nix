# Vendored npm @types/node + undici-types tree shared by the TypeScript
# packages (packages/firecrawl-mcp, packages/arr) and the devshell: one
# node_modules-shaped derivation so tsc and tsserver resolve Node globals
# without any npm install at build or dev time.
{
  stdenv,
  fetchurl,
}:
let
  # This nixpkgs pin removed nodePackages and has no top-level @types/node;
  # vendored from npm with fixed hashes. Dev-time types only — nothing is
  # installed at runtime. 8.9.0 is the max allowed by @types/node 26.6.11's
  # "~8.9.0" range. npm serves scoped tarballs with the filename
  # stripped of its scope (@types/node/-/node-26.6.11.tgz), never
  # @types/node/-/@types/node-26.6.11.tgz.
  npmTarball =
    name: version: hash:
    fetchurl {
      url = "https://registry.npmjs.org/${name}/-/${baseNameOf name}-${version}.tgz";
      inherit hash;
    };
  nodeTypesVersion = "26.6.11";
  nodeTypes =
    npmTarball "@types/node" nodeTypesVersion
      "sha512-uUyQ2XLEz+EXh34lmS3GhKrkqn/8FU7KUiKRpk347At2bmnMVWss45yz8b4FG/tUtmV1tV/+TVkITItPROyeeQ==";
  # Hard dep of @types/node 26 (fetch/Response globals).
  undiciTypes =
    npmTarball "undici-types" "8.9.0"
      "sha512-KTDyRTYX8sWmKXAikPHHSyc63CRPETMctyjKFupcC6OBLXT3xsN0e9aF7m+mIXutFWpUXuedtowG7iLOzp0kQg==";
in
# Unpack a vendored npm tarball into a shared node_modules tree for the
# Nix builds and the devshell (so tsserver resolves @types/node in-editor).
# The tarball's single root dir is not stable across releases (e.g. "node
# v24.19"), so extract whatever it is. cut+sort drain the listing fully;
# head would SIGPIPE tar into a spurious build failure.
stdenv.mkDerivation {
  pname = "node-types";
  version = nodeTypesVersion;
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
    npmUnpack "$out/node_modules/@types/node" ${nodeTypes}
    npmUnpack "$out/node_modules/undici-types" ${undiciTypes}
    runHook postInstall
  '';
}
