# Single entry point for nvfetcher-pinned sources and canonical OCI digest refs.
# Lives beside the nvfetcher output directory, not inside it, because `nvfetcher -o`
# regenerates that directory from scratch.
{
  callPackage,
  lib,
}:
let
  generated = callPackage ./sources/generated.nix { };
  ociRef =
    src:
    let
      parts = builtins.filter builtins.isString (builtins.split "/" src.imageName);
      first = builtins.head parts;
      hasRegistry =
        builtins.length parts > 1 && (first == "localhost" || builtins.match ".*[.:].*" first != null);
      imageName =
        if hasRegistry then
          src.imageName
        else if builtins.length parts == 1 then
          "docker.io/library/${src.imageName}"
        else
          "docker.io/${src.imageName}";
    in
    "${imageName}@${src.imageDigest}";
  oci = lib.mapAttrs (_: entry: ociRef entry.src) (
    lib.filterAttrs (_: entry: (entry.src or null) ? imageDigest) generated
  );
in
generated // { inherit oci ociRef; }
