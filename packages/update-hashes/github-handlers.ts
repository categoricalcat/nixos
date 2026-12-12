// GitHub-backed target handlers (releases, tags, branches, raw commit files).

import crypto from "node:crypto";

import type { RunContext, UpdateOutcome } from "./nix-fod.ts";
import type {
  FetcherKind,
  GoBuildSpec,
  HashFormat,
  TargetOf,
} from "./targets.ts";
import type { GithubAsset } from "./upstreams.ts";

import {
  evalRaw,
  fetchGithubExpression,
  fetchUrlExpression,
  formatHash,
  goModulesExpression,
  hexToSri,
  resolveFodHash,
  statusLabel,
  validateHex,
} from "./nix-fod.ts";
import {
  loadTargetBlock,
  readAllFields,
  readField,
  replaceAllFields,
  replaceField,
  replaceFields,
} from "./rewrite.ts";
import { compareVersionParts } from "./semver.ts";
import {
  fetchHttpsBytes,
  githubLatestCommit,
  githubLatestRelease,
  githubLatestTag,
} from "./upstreams.ts";

const COMMIT_SHA_PREFIX_REGEX = /^([0-9a-fA-F]{40})\/(.+)$/;

const stripPrefix = (value: string, prefix: string): string =>
  prefix && value.startsWith(prefix) ? value.slice(prefix.length) : value;

export async function handleGithubBranch(
  target: TargetOf<"github_branch_go"> | TargetOf<"github_branch_src">,
  context: RunContext,
): Promise<UpdateOutcome> {
  const blockFile = loadTargetBlock(context.repoRoot, target);
  const oldVersion = readField(blockFile.block, "version");
  const oldRevision = readField(blockFile.block, "rev");

  let newRevision = oldRevision;
  let newVersion = oldVersion;

  if (!context.rehash) {
    const latest = await githubLatestCommit(target.owner, target.repo);
    newRevision = latest.sha;
    newVersion = `${target.versionPrefix ?? ""}${latest.date}`;

    if (newRevision === oldRevision) {
      return {
        detail: `${oldVersion} (${oldRevision.slice(0, 7)})`,
        name: target.name,
        status: "current",
      };
    }
  }

  const buildSourceExpression = (hashValue: string): string =>
    fetchGithubExpression({
      hashValue,
      owner: target.owner,
      repo: target.repo,
      rev: newRevision,
    });

  const sourceHash = resolveFodHash(context.repoRoot, buildSourceExpression);
  let updated = replaceFields(blockFile.block, {
    hash: sourceHash,
    ...(!context.rehash && { rev: newRevision, version: newVersion }),
  });

  if (target.kind === "github_branch_go") {
    const sourceExpression = buildSourceExpression(sourceHash);
    const vendorHash = resolveFodHash(context.repoRoot, (vendorValue) =>
      goModulesExpression({
        go: target.go,
        repoRoot: context.repoRoot,
        sourceExpression,
        vendorHash: vendorValue,
        version: newVersion,
      }),
    );
    updated = replaceField(updated, "vendorHash", vendorHash);
  }

  const changed = blockFile.save(updated, context.dryRun);
  return {
    detail: `${oldRevision.slice(0, 7)} -> ${newRevision.slice(0, 7)} (${newVersion})`,
    name: target.name,
    status: statusLabel(changed, context),
    ...(changed && target.note && { warnings: [target.note] }),
  };
}

export async function handleGithubRawFiles(
  target: TargetOf<"github_raw_files">,
  context: RunContext,
): Promise<UpdateOutcome> {
  const blockFile = loadTargetBlock(context.repoRoot, target);
  const urls = readAllFields(blockFile.block, "url", "hash");

  if (urls.length !== target.rawPaths.length) {
    throw new Error(
      `${target.name}: expected ${target.rawPaths.length} URLs, found ${urls.length}`,
    );
  }

  const prefix = `https://raw.githubusercontent.com/${target.owner}/${target.repo}/`;
  const parsedUrls = urls.map((url) => parseRawGithubUrl(url, prefix, target));
  const paths = new Set(
    parsedUrls.map((entry) => decodeURIComponent(entry.fileTail)),
  );

  if (
    paths.size !== urls.length ||
    target.rawPaths.some((file) => !paths.has(file))
  ) {
    throw new Error(`${target.name}: unexpected or duplicate raw file path`);
  }

  let newUrls = urls;
  let detail = `rehashed ${urls.length} files`;

  if (!context.rehash) {
    const { sha } = await githubLatestCommit(
      target.owner,
      target.repo,
      commonDirectoryPrefix(target.rawPaths),
    );

    if (parsedUrls.every((entry) => entry.sha === sha)) {
      return {
        detail: sha.slice(0, 7),
        name: target.name,
        status: "current",
      };
    }

    newUrls = parsedUrls.map((entry) => `${prefix}${sha}/${entry.fileTail}`);
    detail = `updated ${urls.length} files to ${sha.slice(0, 7)}`;
  }

  const newHashes = await Promise.all(
    newUrls.map(async (url) => {
      const bytes = await fetchHttpsBytes(url);
      return hexToSri(crypto.createHash("sha256").update(bytes).digest("hex"));
    }),
  );
  const updated = replaceAllFields(
    context.rehash
      ? blockFile.block
      : replaceAllFields(blockFile.block, "url", newUrls),
    "hash",
    newHashes,
  );
  const changed = blockFile.save(updated, context.dryRun);
  return {
    detail,
    name: target.name,
    status: statusLabel(changed, context),
  };
}

export async function handleGithubReleaseAsset(
  target: TargetOf<"github_release_asset">,
  context: RunContext,
): Promise<UpdateOutcome> {
  const blockFile = loadTargetBlock(context.repoRoot, target);
  const hashField = target.hashField ?? "hash";
  const oldUrl = readField(blockFile.block, "url");

  if (context.rehash) {
    const name = target.namePrefix ? readField(blockFile.block, "name") : "";
    const newHash = resolveAssetHash(context, undefined, oldUrl, target, name);
    const changed = blockFile.save(
      replaceField(blockFile.block, hashField, newHash),
      context.dryRun,
    );
    return {
      detail: "rehashed",
      name: target.name,
      status: statusLabel(changed, context),
    };
  }

  const release = await githubLatestRelease(target.owner, target.repo);
  const matched = release.assets.filter((asset) =>
    target.assetPattern.test(asset.name),
  );

  if (matched.length !== 1 || !matched[0]) {
    throw new Error(
      `${target.name}: expected 1 asset matching ${target.assetPattern}, found ${matched.length}`,
    );
  }

  const asset = matched[0];

  if (asset.browser_download_url === oldUrl) {
    return { detail: release.tag_name, name: target.name, status: "current" };
  }

  const derivationName = target.namePrefix
    ? `${target.namePrefix}${release.tag_name}`
    : "";
  const newHash = resolveAssetHash(
    context,
    asset,
    asset.browser_download_url,
    target,
    derivationName,
  );
  const updates: Record<string, string> = {
    [hashField]: newHash,
    url: asset.browser_download_url,
    ...(target.namePrefix && { name: derivationName }),
  };
  const changed = blockFile.save(
    replaceFields(blockFile.block, updates),
    context.dryRun,
  );
  return {
    detail: release.tag_name,
    name: target.name,
    status: statusLabel(changed, context),
  };
}

export async function handleGithubReleaseGo(
  target: TargetOf<"github_release_go">,
  context: RunContext,
): Promise<UpdateOutcome> {
  const blockFile = loadTargetBlock(context.repoRoot, target);
  const warnings = checkOverrideDroppable(target.go, target.path, context);
  const tagPrefix = target.tagPrefix ?? "";
  const oldVersion = readField(blockFile.block, "version");
  const oldTag = readField(blockFile.block, "tag");

  if (!target.tagLiteral && oldTag !== `${tagPrefix}\${finalAttrs.version}`) {
    throw new Error(`${target.name}: unexpected tag template`);
  }

  const pinnedTag = target.tagLiteral ? oldTag : `${tagPrefix}${oldVersion}`;
  const tag = context.rehash
    ? pinnedTag
    : await githubLatestTag(target.owner, target.repo);

  if (!target.tagLiteral && !tag.startsWith(tagPrefix)) {
    throw new Error(
      `${target.name}: tag ${tag} does not match prefix ${tagPrefix}`,
    );
  }

  const newVersion = context.rehash ? oldVersion : stripPrefix(tag, tagPrefix);

  if (tag === pinnedTag && newVersion === oldVersion && !context.rehash) {
    return {
      detail: oldVersion,
      name: target.name,
      status: "current",
      ...(warnings.length > 0 && { warnings }),
    };
  }

  const buildSourceExpression = (hashValue: string): string =>
    fetchGithubExpression({
      hashValue,
      owner: target.owner,
      repo: target.repo,
      tag,
    });

  const sourceHash = resolveFodHash(context.repoRoot, buildSourceExpression);
  const sourceExpression = buildSourceExpression(sourceHash);
  const vendorHash = resolveFodHash(context.repoRoot, (vendorValue) =>
    goModulesExpression({
      go: target.go,
      repoRoot: context.repoRoot,
      sourceExpression,
      vendorHash: vendorValue,
      version: newVersion,
    }),
  );

  const updates: Record<string, string> = {
    hash: sourceHash,
    vendorHash,
    ...(!context.rehash && { version: newVersion }),
    ...(!context.rehash && target.tagLiteral && { tag }),
  };
  const changed = blockFile.save(
    replaceFields(blockFile.block, updates),
    context.dryRun,
  );
  return {
    detail: `${oldVersion} -> ${newVersion}`,
    name: target.name,
    status: statusLabel(changed, context),
    ...(warnings.length > 0 && { warnings }),
  };
}

export async function handleGithubReleaseMultiAsset(
  target: TargetOf<"github_release_multi_asset">,
  context: RunContext,
): Promise<UpdateOutcome> {
  const blockFile = loadTargetBlock(context.repoRoot, target);
  const tagPrefix = target.tagPrefix ?? "";
  const hashField = target.hashField ?? "hash";
  const oldVersion = readField(blockFile.block, "version");
  const prefix = `https://github.com/${target.owner}/${target.repo}/releases/download/${tagPrefix}`;
  const names = readAllFields(blockFile.block, "url", hashField).map((url) => {
    const name = stripPrefix(url, "${release}/");

    if (url === name || !target.assets.includes(name)) {
      throw new Error(`${target.name}: unknown asset URL ${url}`);
    }

    return name;
  });

  if (
    readField(blockFile.block, "release") !== `${prefix}\${version}` ||
    names.length !== target.assets.length ||
    new Set(names).size !== names.length
  ) {
    throw new Error(`${target.name}: ambiguous asset mapping or release URL`);
  }

  const release = context.rehash
    ? undefined
    : await githubLatestRelease(target.owner, target.repo);

  if (release && !release.tag_name.startsWith(tagPrefix)) {
    throw new Error(
      `${target.name}: unexpected release tag ${release.tag_name}`,
    );
  }

  const newVersion = release
    ? stripPrefix(release.tag_name, tagPrefix)
    : oldVersion;

  if (release && newVersion === oldVersion) {
    return { detail: oldVersion, name: target.name, status: "current" };
  }

  const assetsByName = new Map<string, GithubAsset>();
  const assets = release?.assets ?? [];

  for (const asset of assets) {
    if (!target.assets.includes(asset.name)) continue;

    if (
      assetsByName.has(asset.name) ||
      asset.browser_download_url !== `${prefix}${newVersion}/${asset.name}`
    ) {
      throw new Error(`${target.name}: ambiguous release asset ${asset.name}`);
    }

    assetsByName.set(asset.name, asset);
  }

  const missing = names.filter((name) => !assetsByName.has(name));

  if (release && missing.length > 0) {
    return {
      detail: `${oldVersion} (release ${newVersion} missing ${missing.join(", ")})`,
      name: target.name,
      status: "skipped",
    };
  }

  const newHashes = names.map((name) =>
    resolveAssetHash(
      context,
      assetsByName.get(name),
      `${prefix}${newVersion}/${name}`,
      target,
    ),
  );
  const updated = replaceAllFields(
    context.rehash
      ? blockFile.block
      : replaceField(blockFile.block, "version", newVersion),
    hashField,
    newHashes,
  );
  const changed = blockFile.save(updated, context.dryRun);
  return {
    detail: `${oldVersion} -> ${newVersion}`,
    name: target.name,
    status: statusLabel(changed, context),
  };
}

export async function handleGithubTagSource(
  target: TargetOf<"github_tag_src">,
  context: RunContext,
): Promise<UpdateOutcome> {
  const blockFile = loadTargetBlock(context.repoRoot, target);
  const tagPrefix = target.tagPrefix ?? "";
  const oldTag = readField(blockFile.block, "tag");
  const newTag = context.rehash
    ? oldTag
    : await githubLatestTag(target.owner, target.repo);

  if (newTag === oldTag && !context.rehash) {
    return { detail: oldTag, name: target.name, status: "current" };
  }

  const newHash = resolveFodHash(context.repoRoot, (hashValue) =>
    fetchGithubExpression({
      hashValue,
      owner: target.owner,
      repo: target.repo,
      tag: newTag,
    }),
  );
  const updates: Record<string, string> = {
    hash: newHash,
    ...(!context.rehash && { tag: newTag }),
    ...(!context.rehash &&
      target.namePrefix && {
        name: `${target.namePrefix}${stripPrefix(newTag, tagPrefix)}`,
      }),
  };
  const changed = blockFile.save(
    replaceFields(blockFile.block, updates),
    context.dryRun,
  );
  return {
    detail: `${oldTag} -> ${newTag}`,
    name: target.name,
    status: statusLabel(changed, context),
  };
}

function checkOverrideDroppable(
  go: GoBuildSpec,
  targetPath: string,
  context: RunContext,
): string[] {
  if (go.kind !== "override" || !go.dropCheckMin) return [];
  const upstreamVersion = evalRaw(
    context.repoRoot,
    `pkgs.${go.attribute}.version`,
  );

  if (compareVersionParts(upstreamVersion, go.dropCheckMin) >= 0) {
    return [
      `nixpkgs already ships ${go.attribute} ${upstreamVersion} (>= ${go.dropCheckMin}); override in ${targetPath} can be dropped`,
    ];
  }

  return [];
}

function commonDirectoryPrefix(paths: readonly [string, ...string[]]): string {
  const directories = paths.map((entry) => entry.split("/").slice(0, -1));
  const shared = directories[0] ?? [];
  let length = shared.length;

  for (const segments of directories.slice(1)) {
    let match = 0;

    while (match < length && segments[match] === shared[match]) {
      match += 1;
    }

    length = match;
  }

  return shared.slice(0, length).join("/");
}

function parseRawGithubUrl(
  url: string,
  prefix: string,
  target: TargetOf<"github_raw_files">,
): { readonly fileTail: string; readonly sha: string } {
  if (!url.startsWith(prefix)) {
    throw new Error(`${target.name}: URL does not match ${prefix}: ${url}`);
  }

  const match = COMMIT_SHA_PREFIX_REGEX.exec(url.slice(prefix.length));

  if (!match?.[1] || !match[2]) {
    throw new Error(
      `${target.name}: URL missing 40-char commit SHA after ${prefix}: ${url}`,
    );
  }

  return { fileTail: match[2], sha: match[1] };
}

function resolveAssetHash(
  context: RunContext,
  asset: GithubAsset | undefined,
  url: string,
  options: { readonly fetcher?: FetcherKind; readonly hashFormat?: HashFormat },
  name = "",
): string {
  const fetcher = options.fetcher ?? "fetchurl";
  const format = options.hashFormat ?? "sri";
  const digest = asset?.digest ?? "";

  if (fetcher === "fetchurl" && digest.startsWith("sha256:")) {
    const hexValue = digest.slice("sha256:".length);
    return format === "hex" ? validateHex(hexValue) : hexToSri(hexValue);
  }

  const sri = resolveFodHash(context.repoRoot, (hashValue) =>
    fetchUrlExpression({
      fetcher,
      hashValue,
      ...(name && { name }),
      url,
    }),
  );
  return formatHash(sri, format);
}
