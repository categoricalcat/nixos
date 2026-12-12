// Registry, lockfile, HF LFS, and static handlers + exhaustive dispatcher.

import fs from "node:fs";
import os from "node:os";
import path from "node:path";

import type { RunContext, UpdateOutcome } from "./nix-fod.ts";
import type { Target, TargetOf } from "./targets.ts";

import {
  handleGithubBranch,
  handleGithubRawFiles,
  handleGithubReleaseAsset,
  handleGithubReleaseGo,
  handleGithubReleaseMultiAsset,
  handleGithubTagSource,
} from "./github-handlers.ts";
import {
  fetchUrlExpression,
  findExecutable,
  formatHash,
  nixPath,
  nixString,
  resolveFodHash,
  runCommand,
  statusLabel,
} from "./nix-fod.ts";
import {
  loadTargetBlock,
  matchOnce,
  readAllFields,
  readField,
  replaceAllFields,
  replaceField,
  replaceFields,
  replaceOnce,
} from "./rewrite.ts";
import {
  hfLfsSha256,
  npmNodeTypesLatest,
  pypiPinnedHash,
  pypiSdist,
  pypiWheel,
} from "./upstreams.ts";

const NODE_TYPES_TARBALL_REGEX =
  /(npmTarball\s+"@types\/node"\s+nodeTypesVersion\s+)"sha(?:256|512)-[^"]+"/;
const UNDICI_TARBALL_REGEX =
  /(npmTarball\s+"undici-types"\s+)"([^"]+)"(\s+)"sha(?:256|512)-[^"]+"/;
const FETCHER_VERSION_REGEX =
  /(?:fetcherVersion|"fetcherVersion")\s*=\s*(\d+)\s*;/;

export async function dispatchTarget(
  target: Target,
  context: RunContext,
): Promise<UpdateOutcome> {
  switch (target.kind) {
    case "github_branch_go": {
      return handleGithubBranch(target, context);
    }

    case "github_branch_src": {
      return handleGithubBranch(target, context);
    }

    case "github_raw_files": {
      return handleGithubRawFiles(target, context);
    }

    case "github_release_asset": {
      return handleGithubReleaseAsset(target, context);
    }

    case "github_release_go": {
      return handleGithubReleaseGo(target, context);
    }

    case "github_release_multi_asset": {
      return handleGithubReleaseMultiAsset(target, context);
    }

    case "github_tag_src": {
      return handleGithubTagSource(target, context);
    }

    case "hf_lfs": {
      return handleHfLfs(target, context);
    }

    case "npm_lockfile": {
      return handleNpmLockfile(target, context);
    }

    case "npm_node_types": {
      return handleNpmNodeTypes(target, context);
    }

    case "pypi_sdist": {
      return handlePypi(target, context);
    }

    case "pypi_wheel": {
      return handlePypi(target, context);
    }

    case "sdcpp_pnpm": {
      return handleSdcppPnpm(target, context);
    }

    case "static_fetch": {
      return handleStaticFetch(target, context);
    }
  }
}

async function handleHfLfs(
  target: TargetOf<"hf_lfs">,
  context: RunContext,
): Promise<UpdateOutcome> {
  const blockFile = loadTargetBlock(context.repoRoot, target);
  const repos = readAllFields(blockFile.block, "hfRepo", "sha256");
  const files = readAllFields(blockFile.block, "file", "sha256");

  if (repos.length === 0 || repos.length !== files.length) {
    throw new Error(`${target.name}: mismatched hfRepo/file entries`);
  }

  const newHashes = await Promise.all(
    repos.map((repository, index) =>
      hfLfsSha256(repository, files[index] ?? ""),
    ),
  );
  const changed = blockFile.save(
    replaceAllFields(blockFile.block, "sha256", newHashes),
    context.dryRun,
  );
  return {
    detail: `${newHashes.length} LFS files`,
    name: target.name,
    status: statusLabel(changed, context),
  };
}

function handleNpmLockfile(
  target: TargetOf<"npm_lockfile">,
  context: RunContext,
): UpdateOutcome {
  const blockFile = loadTargetBlock(context.repoRoot, target);
  const packageDirectory = path.dirname(blockFile.filePath);
  const manifestPath = path.join(packageDirectory, "package.json");
  const manifest = fs.readFileSync(manifestPath, "utf8");
  const lockPath = path.join(packageDirectory, "package-lock.json");
  const derivationName = readField(blockFile.block, "name");
  const oldLock = fs.readFileSync(lockPath, "utf8");
  const temporaryDirectory = fs.mkdtempSync(
    path.join(os.tmpdir(), "update-hashes-npm-"),
  );

  try {
    const temporaryLock = path.join(temporaryDirectory, "package-lock.json");
    fs.writeFileSync(path.join(temporaryDirectory, "package.json"), manifest);
    fs.writeFileSync(temporaryLock, oldLock);

    if (!context.rehash) {
      runCommand(
        findExecutable("npm"),
        ["update", "--package-lock-only", "--no-audit", "--no-fund"],
        { cwd: temporaryDirectory },
      );
    }

    const newLock = fs.readFileSync(temporaryLock, "utf8");

    if (newLock === oldLock && !context.rehash) {
      return {
        detail: "lockfile up to date",
        name: target.name,
        status: "current",
      };
    }

    const newHash = resolveFodHash(context.repoRoot, (hashValue) =>
      [
        "pkgs.fetchNpmDeps {",
        `  name = ${nixString(derivationName)};`,
        `  src = ${nixPath(temporaryDirectory)};`,
        `  hash = ${nixString(hashValue)};`,
        "}",
      ].join("\n"),
    );
    const changed = blockFile.save(
      replaceField(blockFile.block, "hash", newHash),
      context.dryRun,
      { after: newLock, before: oldLock, filePath: lockPath },
      { after: manifest, before: manifest, filePath: manifestPath },
    );
    return {
      detail: changed ? "package-lock.json + npmDeps" : "current",
      name: target.name,
      status: statusLabel(changed, context),
    };
  } finally {
    fs.rmSync(temporaryDirectory, { force: true, recursive: true });
  }
}

async function handleNpmNodeTypes(
  target: TargetOf<"npm_node_types">,
  context: RunContext,
): Promise<UpdateOutcome> {
  const blockFile = loadTargetBlock(context.repoRoot, target);
  const oldVersion = readField(blockFile.block, "nodeTypesVersion");
  const undiciMatch = matchOnce(
    blockFile.block,
    UNDICI_TARBALL_REGEX,
    "undici-types npmTarball",
  );

  if (!undiciMatch?.[2]) {
    throw new Error(`${target.name}: undici-types npmTarball entry not found`);
  }

  const oldUndiciVersion = undiciMatch[2];
  const latest = await npmNodeTypesLatest(
    context.rehash
      ? { nodeVersion: oldVersion, undiciVersion: oldUndiciVersion }
      : undefined,
  );

  if (
    latest.nodeVersion === oldVersion &&
    latest.undiciVersion === oldUndiciVersion &&
    !context.rehash
  ) {
    return {
      detail: `@types/node ${oldVersion} (undici ${oldUndiciVersion})`,
      name: target.name,
      status: "current",
    };
  }

  let updated = replaceField(
    blockFile.block,
    "nodeTypesVersion",
    latest.nodeVersion,
  );
  updated = replaceOnce(
    updated,
    NODE_TYPES_TARBALL_REGEX,
    (match) => `${match[1] ?? ""}"${latest.nodeSri}"`,
    `${target.name}: @types/node npmTarball`,
  );
  updated = replaceOnce(
    updated,
    UNDICI_TARBALL_REGEX,
    (match) =>
      `${match[1] ?? ""}${nixString(latest.undiciVersion)}${match[3] ?? ""}"${latest.undiciSri}"`,
    `${target.name}: undici-types npmTarball`,
  );
  const changed = blockFile.save(updated, context.dryRun);
  return {
    detail: `${oldVersion} -> ${latest.nodeVersion} (undici ${oldUndiciVersion} -> ${latest.undiciVersion})`,
    name: target.name,
    status: statusLabel(changed, context),
  };
}

async function handlePypi(
  target: TargetOf<"pypi_sdist" | "pypi_wheel">,
  context: RunContext,
): Promise<UpdateOutcome> {
  const blockFile = loadTargetBlock(context.repoRoot, target);
  const oldVersion = readField(blockFile.block, "version");
  const isWheel = target.kind === "pypi_wheel";
  const useUrl = isWheel || target.updateUrl;
  const oldUrl = useUrl ? readField(blockFile.block, "url") : undefined;

  if (context.rehash) {
    const hash = await pypiPinnedHash(
      target.pypiName,
      oldVersion,
      oldUrl === undefined
        ? { filename: `${target.pypiName}-${oldVersion}.tar.gz` }
        : { type: isWheel ? "bdist_wheel" : "sdist", url: oldUrl },
    );
    const changed = blockFile.save(
      replaceField(blockFile.block, "hash", hash),
      context.dryRun,
    );
    return {
      detail: oldVersion,
      name: target.name,
      status: statusLabel(changed, context),
    };
  }

  const abi = isWheel ? context.pythonAbi() : "";
  const resolved = isWheel
    ? await pypiWheel(target.pypiName, abi)
    : await pypiSdist(target.pypiName);
  const expectedFilename = `${target.pypiName}-${resolved.version}.tar.gz`;

  if (
    !useUrl &&
    "filename" in resolved &&
    resolved.filename !== expectedFilename
  ) {
    return {
      detail: `${oldVersion} (upstream sdist ${resolved.filename} does not match expected ${expectedFilename})`,
      name: target.name,
      status: "skipped",
    };
  }

  const suffix = isWheel ? ` (${abi})` : "";

  if (resolved.version === oldVersion && (!useUrl || oldUrl === resolved.url)) {
    return {
      detail: oldVersion + suffix,
      name: target.name,
      status: "current",
    };
  }

  const changed = blockFile.save(
    replaceFields(blockFile.block, {
      hash: resolved.sri,
      ...(useUrl && { url: resolved.url }),
      version: resolved.version,
    }),
    context.dryRun,
  );
  return {
    detail: `${oldVersion} -> ${resolved.version}${suffix}`,
    name: target.name,
    status: statusLabel(changed, context),
  };
}

function handleSdcppPnpm(
  target: TargetOf<"sdcpp_pnpm">,
  context: RunContext,
): UpdateOutcome {
  const blockFile = loadTargetBlock(context.repoRoot, target);
  const versionMatch = matchOnce(
    blockFile.block,
    FETCHER_VERSION_REGEX,
    "fetcherVersion",
  );

  if (!versionMatch?.[1]) {
    throw new Error(`${target.name}: missing fetcherVersion in block`);
  }

  const fetcherVersion = versionMatch[1];
  const newHash = resolveFodHash(context.repoRoot, (hashValue) =>
    [
      "pkgs.fetchPnpmDeps {",
      '  pname = "sdcpp-webui";',
      "  inherit (pkgs.stable-diffusion-cpp) version;",
      '  src = pkgs.stable-diffusion-cpp.src + "/examples/server/frontend";',
      "  pnpm = pkgs.pnpm_10;",
      `  fetcherVersion = ${fetcherVersion};`,
      `  hash = ${nixString(hashValue)};`,
      "}",
    ].join("\n"),
  );
  const changed = blockFile.save(
    replaceField(blockFile.block, "hash", newHash),
    context.dryRun,
  );
  return {
    detail: changed ? "pnpmDeps updated" : "matches nixpkgs",
    name: target.name,
    status: statusLabel(changed, context),
  };
}

function handleStaticFetch(
  target: TargetOf<"static_fetch">,
  context: RunContext,
): UpdateOutcome {
  const blockFile = loadTargetBlock(context.repoRoot, target);
  const hashField = target.hashField ?? "hash";
  const format = target.hashFormat ?? "sri";
  const url = interpolateStaticUrl(
    blockFile.block,
    readField(blockFile.block, "url"),
  );
  const sri = resolveFodHash(context.repoRoot, (hashValue) =>
    fetchUrlExpression({
      ...(target.curlOptions !== undefined && {
        curlOptions: target.curlOptions,
      }),
      ...(target.fetcher !== undefined && { fetcher: target.fetcher }),
      hashValue,
      url,
    }),
  );
  const changed = blockFile.save(
    replaceField(blockFile.block, hashField, formatHash(sri, format)),
    context.dryRun,
  );
  return {
    detail: changed ? "rehashed" : "verified",
    name: target.name,
    status: statusLabel(changed, context),
  };
}

function interpolateStaticUrl(block: string, rawUrl: string): string {
  let resolved = rawUrl;

  for (const variable of ["productManagerVersion", "version"]) {
    const bareToken = `\${${variable}}`;
    const finalToken = `\${finalAttrs.${variable}}`;
    if (!resolved.includes(bareToken) && !resolved.includes(finalToken))
      continue;
    const value = readField(block, variable);
    resolved = resolved
      .replaceAll(bareToken, () => value)
      .replaceAll(finalToken, () => value);
  }

  return resolved;
}
