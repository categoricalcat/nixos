// Declarative SSOT registry of all pinned hashes in the repository.

export type FetcherKind = "fetchurl" | "fetchzip";

export type GoBuildSpec =
  | {
      readonly attribute: string;
      readonly clearPatches?: boolean;
      readonly dropCheckMin?: string;
      readonly kind: "override";
    }
  | { readonly kind: "buildGoModule"; readonly pname: string }
  | { readonly kind: "callPackage"; readonly path: string };

export type HashFormat = "hex" | "sri";

export type Target =
  | (GithubRepository &
      HashFieldOptions &
      TargetBase & {
        readonly assetPattern: RegExp;
        readonly kind: "github_release_asset";
        readonly namePrefix?: string;
      })
  | (GithubRepository &
      HashFieldOptions &
      TargetBase & {
        readonly assets: readonly [string, ...string[]];
        readonly kind: "github_release_multi_asset";
        readonly tagPrefix?: string;
      })
  | (GithubRepository &
      TargetBase & {
        readonly go: GoBuildSpec;
        readonly kind: "github_branch_go";
        readonly note?: string;
        readonly versionPrefix?: string;
      })
  | (GithubRepository &
      TargetBase & {
        readonly go: GoBuildSpec;
        readonly kind: "github_release_go";
        readonly tagLiteral?: boolean;
        readonly tagPrefix?: string;
      })
  | (GithubRepository &
      TargetBase & {
        readonly kind: "github_branch_src";
        readonly note?: string;
        readonly versionPrefix?: string;
      })
  | (GithubRepository &
      TargetBase & {
        readonly kind: "github_raw_files";
        readonly rawPaths: readonly [string, ...string[]];
      })
  | (GithubRepository &
      TargetBase & {
        readonly kind: "github_tag_src";
        readonly namePrefix?: string;
        readonly tagPrefix?: string;
      })
  | (HashFieldOptions &
      TargetBase & {
        readonly curlOptions?: readonly string[];
        readonly kind: "static_fetch";
      })
  | (TargetBase & { readonly kind: "hf_lfs" })
  | (TargetBase & { readonly kind: "npm_lockfile" })
  | (TargetBase & { readonly kind: "npm_node_types" })
  | (TargetBase & {
      readonly kind: "pypi_sdist";
      readonly pypiName: string;
      readonly updateUrl?: boolean;
    })
  | (TargetBase & { readonly kind: "pypi_wheel"; readonly pypiName: string })
  | (TargetBase & { readonly kind: "sdcpp_pnpm" });

export type TargetKind = Target["kind"];

export type TargetOf<K extends TargetKind> = Extract<
  Target,
  { readonly kind: K }
>;

interface GithubRepository {
  readonly owner: string;
  readonly repo: string;
}

interface HashFieldOptions {
  readonly fetcher?: FetcherKind;
  readonly hashField?: string;
  readonly hashFormat?: HashFormat;
}

interface TargetBase {
  readonly endMarker?: string;
  readonly hashCount: number;
  readonly name: string;
  readonly path: string;
  readonly startMarker: string;
}

export const TARGETS: readonly Target[] = [
  // --- GitHub releases / tags ------------------------------------------------
  {
    endMarker: "vendorHash =",
    go: { kind: "buildGoModule", pname: "torrent-indexer" },
    hashCount: 2,
    kind: "github_release_go",
    name: "torrent-indexer",
    owner: "felipemarinho97",
    path: "packages/arr/services.nix",
    repo: "torrent-indexer",
    startMarker: 'pname = "torrent-indexer";',
    tagPrefix: "v",
  },
  {
    endMarker: "vendorHash =",
    go: {
      attribute: "tailscale",
      clearPatches: true,
      dropCheckMin: "1.106.4",
      kind: "override",
    },
    hashCount: 2,
    kind: "github_release_go",
    name: "tailscale",
    owner: "tailscale",
    path: "nix/overlays.nix",
    repo: "tailscale",
    startMarker: "tailscale = prev.tailscale.overrideAttrs",
    tagLiteral: true,
    tagPrefix: "v",
  },
  {
    hashCount: 1,
    kind: "github_tag_src",
    name: "soularr",
    owner: "mrusse",
    path: "packages/arr/slskd.nix",
    repo: "soularr",
    startMarker: "soularrSrc = pkgs.fetchFromGitHub {",
    tagPrefix: "v",
  },
  {
    hashCount: 1,
    kind: "github_tag_src",
    name: "virtuosity-drums",
    namePrefix: "virtuosity-drums-",
    owner: "sfzinstruments",
    path: "modules/audio/home.nix",
    repo: "virtuosity_drums",
    startMarker: '"Audio/sfz/virtuosity-drums".source = pkgs.fetchFromGitHub {',
    tagPrefix: "v",
  },
  {
    assetPattern: /^free-midi-chords-.*\.zip$/,
    hashCount: 1,
    hashField: "sha256",
    hashFormat: "hex",
    kind: "github_release_asset",
    name: "free-midi-chords",
    owner: "ldrolez",
    path: "modules/audio/home.nix",
    repo: "free-midi-chords",
    startMarker: "chords = {",
  },
  {
    assetPattern: /^faudio-.*\.tar\.xz$/,
    fetcher: "fetchzip",
    hashCount: 1,
    kind: "github_release_asset",
    name: "faudio",
    namePrefix: "faudio-",
    owner: "Kron4ek",
    path: "modules/audio/toontrack.nix",
    repo: "FAudio-Builds",
    startMarker: "faudio = pkgs.fetchzip {",
  },
  {
    assets: [
      "rustortion-standalone-x86_64-unknown-linux-gnu.tar.xz",
      "Rustortion-linux-x86_64.zip",
    ],
    endMarker: "srcs = [",
    hashCount: 2,
    hashField: "sha256",
    hashFormat: "hex",
    kind: "github_release_multi_asset",
    name: "rustortion",
    owner: "OpenSauce",
    path: "modules/audio/packages/rustortion.nix",
    repo: "rustortion",
    startMarker: 'version = "',
    tagPrefix: "v",
  },
  // --- GitHub branch commits -------------------------------------------------
  {
    endMarker: "vendorHash =",
    go: { kind: "callPackage", path: "packages/tpm-fido2" },
    hashCount: 2,
    kind: "github_branch_go",
    name: "tpm-fido2",
    owner: "mc256",
    path: "packages/tpm-fido2/default.nix",
    repo: "tpm-fido2-thinkpad-linux",
    startMarker: 'pname = "tpm-fido2";',
    versionPrefix: "unstable-",
  },
  {
    endMarker: "vendorHash =",
    go: {
      kind: "callPackage",
      path: "modules/services/monitoring/adguard-exporter/package.nix",
    },
    hashCount: 2,
    kind: "github_branch_go",
    name: "adguard-exporter",
    owner: "znand-dev",
    path: "modules/services/monitoring/adguard-exporter/package.nix",
    repo: "adguardexporter",
    startMarker: 'pname = "adguard-exporter";',
    versionPrefix: "unstable-",
  },
  {
    endMarker: "src = pkgs.fetchFromGitHub {",
    hashCount: 1,
    kind: "github_branch_src",
    name: "yabridge",
    note: "verify local yabridge patches still apply",
    owner: "robbert-vdh",
    path: "modules/audio/wine-launcher.nix",
    repo: "yabridge",
    startMarker: "yabridge = (pkgs.yabridge.override",
    versionPrefix: "5.1.1-unstable-",
  },
  {
    hashCount: 2,
    kind: "github_raw_files",
    name: "sillytavern-preset",
    owner: "SpicyMarinara",
    path: "hosts/yifuwuqi/services.nix",
    rawPaths: [
      "Marinara's Essentials/Preset/Marinara's Spaghetti Recipe.json",
      "Marinara's Essentials/Logit Bias/Marinara's Logit Bias.json",
    ],
    repo: "SillyTavern-Settings",
    startMarker: "presetBase = {",
  },
  // --- PyPI packages ---------------------------------------------------------
  {
    endMarker: "src = pkgs.fetchPypi {",
    hashCount: 1,
    kind: "pypi_sdist",
    name: "slskd-api",
    path: "packages/arr/slskd.nix",
    pypiName: "slskd-api",
    startMarker: 'pname = "slskd-api";',
  },
  {
    endMarker: "src = fetchurl {",
    hashCount: 1,
    kind: "pypi_sdist",
    name: "fsb5",
    path: "packages/zero-parades/default.nix",
    pypiName: "fsb5",
    startMarker: "fsb5 = python3.pkgs.buildPythonPackage",
  },
  {
    endMarker: "src = fetchurl {",
    hashCount: 1,
    kind: "pypi_sdist",
    name: "tpk_ar",
    path: "packages/zero-parades/default.nix",
    pypiName: "tpk_ar",
    startMarker: "tpk_ar = python3.pkgs.buildPythonPackage",
    updateUrl: true,
  },
  {
    endMarker: "src = fetchurl {",
    hashCount: 1,
    kind: "pypi_wheel",
    name: "unitypy",
    path: "packages/zero-parades/default.nix",
    pypiName: "UnityPy",
    startMarker: "unitypy = python3.pkgs.buildPythonPackage",
  },
  // --- npm registry & lockfiles ----------------------------------------------
  {
    endMarker: "undiciTypes =",
    hashCount: 2,
    kind: "npm_node_types",
    name: "node-types",
    path: "nix/node-types.nix",
    startMarker: "nodeTypesVersion =",
  },
  {
    hashCount: 1,
    kind: "npm_lockfile",
    name: "eslint-env",
    path: "packages/eslint/default.nix",
    startMarker: "npmDeps = fetchNpmDeps {",
  },
  // --- Derived-from-nixpkgs lockfiles ----------------------------------------
  {
    hashCount: 1,
    kind: "sdcpp_pnpm",
    name: "sdcpp-webui",
    path: "modules/services/ai/sd-cpp.nix",
    startMarker: "pnpmDeps = pkgs.fetchPnpmDeps {",
  },
  // --- HuggingFace runtime weights -------------------------------------------
  {
    hashCount: 2,
    kind: "hf_lfs",
    name: "noobai-models",
    path: "modules/services/ai/models.nix",
    startMarker: "files = {",
  },
  // --- Vendor CDNs & static datasets (opt-in) --------------------------------
  {
    curlOptions: ["--referer", "https://www.ikmultimedia.com/"],
    endMarker: "productManagerSetup = pkgs.fetchzip {",
    fetcher: "fetchzip",
    hashCount: 1,
    kind: "static_fetch",
    name: "amplitube",
    path: "modules/audio/amplitube.nix",
    startMarker: "productManagerVersion =",
  },
  {
    endMarker: "src = fetchurl {",
    hashCount: 1,
    kind: "static_fetch",
    name: "amp-locker",
    path: "modules/audio/packages/amp-locker.nix",
    startMarker: 'pname = "amp-locker";',
  },
  {
    endMarker: "src = fetchurl {",
    hashCount: 1,
    kind: "static_fetch",
    name: "drum-locker",
    path: "modules/audio/packages/drum-locker.nix",
    startMarker: 'pname = "drum-locker";',
  },
  {
    endMarker: "src = fetchurl {",
    hashCount: 1,
    kind: "static_fetch",
    name: "mt-power-drum-kit",
    path: "modules/audio/packages/mt-power-drum-kit.nix",
    startMarker: 'pname = "mt-power-drum-kit";',
  },
  {
    hashCount: 1,
    hashField: "sha256",
    hashFormat: "hex",
    kind: "static_fetch",
    name: "drums-groove",
    path: "modules/audio/home.nix",
    startMarker: "drums-groove = {",
  },
  {
    hashCount: 1,
    hashField: "sha256",
    hashFormat: "hex",
    kind: "static_fetch",
    name: "piano-maestro",
    path: "modules/audio/home.nix",
    startMarker: "piano-maestro = {",
  },
  {
    hashCount: 1,
    hashField: "sha256",
    hashFormat: "hex",
    kind: "static_fetch",
    name: "songs-lakh-clean",
    path: "modules/audio/home.nix",
    startMarker: "songs-lakh-clean = {",
  },
];
