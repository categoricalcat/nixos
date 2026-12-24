# llama.cpp b13685 (2026-12-24) for Muse Glimmer 1.5, pinned via nvfetcher.
#
# The nixpkgs pin packages v1.1.1 / build 12977 (2026-12-04), before the
# 2026-12-18 Muse Glimmer 1.5 release and the tool-parser fixes in b13580.
# Upstream stable v1.2.0 (2026-12-16) predates 1.5; nvfetcher tracks the
# newest pre-release build tag (llama-cpp, b13685 at time of writing).
#
# b13683 introduced a bundled Shaderc runtime compiler whose git-sync-deps
# checkout cannot be fetched inside the Nix sandbox. The same revisions from
# its sources.json are pinned as llama-cpp-{shaderc,glslang,spirv-tools,
# spirv-headers} and assembled as the GGML_VULKAN_SHADERC_SOURCE_DIR checkout.
#
# The embedded Llama Chat UI (`LLAMA_BUILD_UI`) is OFF upstream; skip the
# npm build (the router runs --no-ui) so the build needs no unmanaged npm hash.
{
  lib,
  runCommand,
  python3,
  llama-cpp,
  sources,
  backend ? "vulkan",
}:

assert lib.assertOneOf "backend" backend [
  "vulkan"
  "rocm"
];

let
  isVulkan = backend == "vulkan";
  release = sources."llama-cpp";
  # Bind version metadata to the reviewed nvfetcher tag so an automatic bump
  # fails evaluation until semver, commit, and Shaderc pins are reviewed.
  reviewed =
    {
      b13685 = {
        semver = "1.2.0";
        commit = "5f85959";
      };
    }
    .${release.version}
      or (throw "packages/llama-cpp: unreviewed llama-cpp tag '${release.version}'; update reviewed metadata and Shaderc pins");
  buildNumber = lib.removePrefix "b" release.version;

  shadercDeps = lib.genAttrs [
    "shaderc"
    "glslang"
    "spirv-tools"
    "spirv-headers"
  ] (name: sources."llama-cpp-${name}");

  pinnedShadercRevs = builtins.toJSON (lib.mapAttrs (_: dep: dep.version) shadercDeps);

  shadercSource = runCommand "llama-cpp-shaderc-source" { } ''
    mkdir -p "$out/third_party"
    cp -r --no-preserve=mode "${shadercDeps.shaderc.src}/." "$out/"
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (name: dep: ''ln -s "${dep.src}" "$out/third_party/${name}"'') (
        removeAttrs shadercDeps [ "shaderc" ]
      )
    )}
  '';

  replacedFlagKeys = [
    "LLAMA_BUILD_NUMBER"
    "LLAMA_BUILD_COMMIT"
    "GGML_VULKAN_SHADERC_SOURCE_DIR"
  ];
  isReplacedFlag =
    flag:
    lib.any (key: lib.hasPrefix "-D${key}=" flag || lib.hasPrefix "-D${key}:" flag) replacedFlagKeys;

  base = llama-cpp.override {
    vulkanSupport = isVulkan;
    rocmSupport = !isVulkan;
  };
in
base.overrideAttrs (old: {
  version = "${reviewed.semver}-${release.version}";
  inherit (release) src;
  preConfigure = lib.optionalString isVulkan ''
    python3 - ${lib.escapeShellArg pinnedShadercRevs} <<'PY'
    import json, sys

    expected = json.loads(sys.argv[1])
    manifest_path = "ggml/src/ggml-vulkan/cmake/shaderc/sources.json"
    with open(manifest_path) as f:
        manifest = json.load(f)

    if set(manifest) != set(expected):
        raise SystemExit(
            f"{manifest_path}: keys {sorted(manifest)} != pinned {sorted(expected)}"
        )

    mismatches = [
        f"{name}: manifest={manifest[name]['url'].rsplit('/', 1)[-1]} pinned={want}"
        for name, want in expected.items()
        if manifest[name]["url"].rsplit("/", 1)[-1] != want
    ]
    if mismatches:
        raise SystemExit(
            f"{manifest_path} revision mismatch: " + "; ".join(mismatches)
        )
    PY
  '';
  npmDeps = null;
  npmDepsHash = null;
  nativeBuildInputs =
    builtins.filter (
      p:
      let
        n = p.name or "";
      in
      !(lib.hasPrefix "nodejs" n) && !(lib.hasInfix "npm" n)
    ) old.nativeBuildInputs
    ++ lib.optional isVulkan python3;
  cmakeFlags =
    builtins.filter (flag: !(isReplacedFlag flag)) old.cmakeFlags
    ++ [
      (lib.cmakeFeature "LLAMA_BUILD_NUMBER" buildNumber)
      (lib.cmakeFeature "LLAMA_BUILD_COMMIT" reviewed.commit)
    ]
    ++ lib.optionals isVulkan [
      (lib.cmakeFeature "GGML_VULKAN_SHADERC_SOURCE_DIR" "${shadercSource}")
    ];
})
