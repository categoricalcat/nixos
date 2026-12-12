// Upstream HTTPS metadata clients (GitHub, PyPI, npm, HuggingFace).

import type { PypiReleaseFile } from "./semver.ts";

import {
  findExecutable,
  hexToSri,
  runCommand,
  sriToHex,
  validateHex,
} from "./nix-fod.ts";
import {
  compareVersionParts,
  isPrerelease,
  resolveSemverRange,
  selectPypiWheel,
} from "./semver.ts";

const USER_AGENT = "nixos-update-hashes/1.0";
const REQUEST_TIMEOUT_MS = 30_000;

export interface GithubAsset {
  readonly browser_download_url: string;
  readonly digest?: string;
  readonly name: string;
}

export interface GithubRelease {
  readonly assets: readonly GithubAsset[];
  readonly tag_name: string;
}

const githubTokenCache: { value?: string } = {};

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

const asString = (value: unknown, label: string): string => {
  if (typeof value !== "string" || value === "") {
    throw new TypeError(`Expected non-empty string for ${label}`);
  }

  return value;
};

export async function fetchHttpsBytes(
  url: string,
  options: {
    body?: string;
    headers?: Record<string, string>;
    method?: string;
  } = {},
): Promise<Buffer> {
  if (!url.startsWith("https://")) {
    throw new Error(`Refusing non-HTTPS URL: ${url}`);
  }

  const init: RequestInit = {
    headers: { "User-Agent": USER_AGENT, ...options.headers },
    method: options.method ?? (options.body === undefined ? "GET" : "POST"),
    signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
  };
  if (options.body !== undefined) init.body = options.body;

  const response = await fetch(url, init);

  if (!response.ok) {
    throw new Error(`HTTP ${response.status} fetching ${url}`);
  }

  return Buffer.from(await response.arrayBuffer());
}

export async function fetchHttpsJson(
  url: string,
  options: { headers?: Record<string, string>; payload?: unknown } = {},
): Promise<unknown> {
  const headers: Record<string, string> = {
    Accept: "application/json",
    ...options.headers,
  };
  const requestOptions: { body?: string; headers: Record<string, string> } = {
    headers,
  };

  if (options.payload !== undefined) {
    headers["Content-Type"] = "application/json";
    requestOptions.body = JSON.stringify(options.payload);
  }

  const bytes = await fetchHttpsBytes(url, requestOptions);
  return JSON.parse(bytes.toString("utf8")) as unknown;
}

export async function githubLatestCommit(
  owner: string,
  repository: string,
  filePath = "",
): Promise<{ readonly date: string; readonly sha: string }> {
  const query = filePath
    ? `?per_page=1&path=${encodeURIComponent(filePath)}`
    : "?per_page=1";
  const data = await fetchHttpsJson(
    `https://api.github.com/repos/${owner}/${repository}/commits${query}`,
    { headers: githubHeaders() },
  );

  if (!Array.isArray(data) || data.length === 0 || !isRecord(data[0])) {
    throw new Error(
      `No commits found for ${owner}/${repository} (path=${filePath})`,
    );
  }

  const top = data[0];
  const commit = isRecord(top["commit"]) ? top["commit"] : {};
  const committer = isRecord(commit["committer"]) ? commit["committer"] : {};
  return {
    date: asString(committer["date"], "commit.committer.date").slice(0, 10),
    sha: asString(top["sha"], "commit.sha"),
  };
}

export async function githubLatestRelease(
  owner: string,
  repository: string,
): Promise<GithubRelease> {
  const data = await fetchHttpsJson(
    `https://api.github.com/repos/${owner}/${repository}/releases/latest`,
    { headers: githubHeaders() },
  );

  if (!isRecord(data)) {
    throw new TypeError(`Invalid release JSON for ${owner}/${repository}`);
  }

  const rawAssets = Array.isArray(data["assets"]) ? data["assets"] : [];
  const assets: GithubAsset[] = [];

  for (const item of rawAssets) {
    if (!isRecord(item)) continue;
    const digest =
      typeof item["digest"] === "string" ? item["digest"] : undefined;
    assets.push({
      browser_download_url: asString(
        item["browser_download_url"],
        "asset.browser_download_url",
      ),
      name: asString(item["name"], "asset.name"),
      ...(digest !== undefined && { digest }),
    });
  }

  return { assets, tag_name: asString(data["tag_name"], "release.tag_name") };
}

export async function githubLatestTag(
  owner: string,
  repository: string,
): Promise<string> {
  try {
    const release = await githubLatestRelease(owner, repository);
    return release.tag_name;
  } catch (error) {
    if (!(error instanceof Error) || !error.message.startsWith("HTTP 404")) {
      throw error;
    }
  }

  const data = await fetchHttpsJson(
    `https://api.github.com/repos/${owner}/${repository}/tags?per_page=30`,
    { headers: githubHeaders() },
  );

  if (!Array.isArray(data)) {
    throw new TypeError(`Invalid tags JSON for ${owner}/${repository}`);
  }

  const names = data
    .filter((item): item is Record<string, unknown> => isRecord(item))
    .map((item) => item["name"])
    .filter((name): name is string => typeof name === "string" && name !== "");
  const stable = names.filter((name) => !isPrerelease(name));
  const candidates = stable.length > 0 ? stable : names;
  const best = candidates.toSorted(compareVersionParts).at(-1);

  if (!best) throw new Error(`No tags found for ${owner}/${repository}`);
  return best;
}

export async function hfLfsSha256(
  hfRepository: string,
  filePath: string,
): Promise<string> {
  const entries = await fetchHttpsJson(
    `https://huggingface.co/api/models/${hfRepository}/paths-info/main`,
    { payload: { paths: [filePath] } },
  );

  if (
    !Array.isArray(entries) ||
    entries.length === 0 ||
    !isRecord(entries[0])
  ) {
    throw new Error(`No LFS metadata for ${hfRepository}/${filePath}`);
  }

  const lfs = isRecord(entries[0]["lfs"]) ? entries[0]["lfs"] : {};
  return validateHex(
    asString(lfs["oid"], `${hfRepository}/${filePath} lfs.oid`),
  );
}

export async function npmNodeTypesLatest(pins?: {
  readonly nodeVersion: string;
  readonly undiciVersion: string;
}): Promise<{
  readonly nodeSri: string;
  readonly nodeVersion: string;
  readonly undiciSri: string;
  readonly undiciVersion: string;
}> {
  const reference = pins?.nodeVersion ?? "latest";
  const nodeMeta = await fetchHttpsJson(
    `https://registry.npmjs.org/@types/node/${reference}`,
  );

  if (!isRecord(nodeMeta)) {
    throw new TypeError("Invalid @types/node metadata");
  }

  const nodeDistribution = isRecord(nodeMeta["dist"]) ? nodeMeta["dist"] : {};
  const nodeDependencies = isRecord(nodeMeta["dependencies"])
    ? nodeMeta["dependencies"]
    : {};
  const nodeVersion = asString(nodeMeta["version"], "@types/node.version");

  if (pins && nodeVersion !== pins.nodeVersion) {
    throw new Error(`Pinned @types/node ${reference} unavailable`);
  }

  const nodeSri = asString(
    nodeDistribution["integrity"],
    "@types/node.dist.integrity",
  );
  sriToHex(nodeSri);

  const undiciMeta = await fetchHttpsJson(
    "https://registry.npmjs.org/undici-types",
  );

  if (!isRecord(undiciMeta) || !isRecord(undiciMeta["versions"])) {
    throw new TypeError("Invalid undici-types metadata");
  }

  const versions = undiciMeta["versions"];
  const undiciVersion =
    pins?.undiciVersion ??
    resolveSemverRange(
      Object.keys(versions),
      asString(
        nodeDependencies["undici-types"],
        "@types/node.dependencies.undici-types",
      ),
    );
  const undiciEntry = isRecord(versions[undiciVersion])
    ? versions[undiciVersion]
    : {};
  const undiciDistribution = isRecord(undiciEntry["dist"])
    ? undiciEntry["dist"]
    : {};
  const undiciSri = asString(
    undiciDistribution["integrity"],
    "undici-types.dist.integrity",
  );
  sriToHex(undiciSri);
  return { nodeSri, nodeVersion, undiciSri, undiciVersion };
}

export async function pypiPinnedHash(
  packageName: string,
  version: string,
  pin: { filename: string } | { type: "bdist_wheel" | "sdist"; url: string },
): Promise<string> {
  const data = await pypiMetadata(packageName);
  const releases = isRecord(data["releases"]) ? data["releases"] : {};
  const files = releases[version];
  const matches = Array.isArray(files)
    ? files.filter(
        (item) =>
          isRecord(item) &&
          ("url" in pin
            ? item["packagetype"] === pin.type && item["url"] === pin.url
            : item["packagetype"] === "sdist" &&
              item["filename"] === pin.filename),
      )
    : [];
  const file = matches[0];

  if (matches.length !== 1 || !isRecord(file) || !isRecord(file["digests"])) {
    throw new Error(
      `Expected one pinned artifact for ${packageName}==${version}`,
    );
  }

  return hexToSri(
    asString(file["digests"]["sha256"], "pinned artifact sha256"),
  );
}

export async function pypiSdist(packageName: string): Promise<{
  readonly filename: string;
  readonly sri: string;
  readonly url: string;
  readonly version: string;
}> {
  const data = await pypiMetadata(packageName);
  const info = isRecord(data["info"]) ? data["info"] : {};
  const version = asString(info["version"], "pypi.info.version");
  const files = data["urls"];

  if (!Array.isArray(files)) {
    throw new TypeError(`No release files for PyPI ${packageName}==${version}`);
  }

  for (const item of files) {
    if (
      !isRecord(item) ||
      item["packagetype"] !== "sdist" ||
      item["yanked"] === true
    )
      continue;
    const digests = isRecord(item["digests"]) ? item["digests"] : {};
    return {
      filename: asString(item["filename"], "sdist.filename"),
      sri: hexToSri(asString(digests["sha256"], "sdist.digests.sha256")),
      url: asString(item["url"], "sdist.url"),
      version,
    };
  }

  throw new Error(`No sdist found for PyPI package ${packageName}==${version}`);
}

export async function pypiWheel(
  packageName: string,
  abiTag: string,
): Promise<{
  readonly sri: string;
  readonly url: string;
  readonly version: string;
}> {
  const data = await pypiMetadata(packageName);

  if (!isRecord(data["releases"])) {
    throw new TypeError(`Invalid PyPI JSON for ${packageName}`);
  }

  return selectPypiWheel(parsePypiReleases(data["releases"]), abiTag);
}

function githubHeaders(): Record<string, string> {
  const headers: Record<string, string> = {
    Accept: "application/vnd.github+json",
  };
  const token = resolveGithubToken();
  if (token) headers["Authorization"] = `Bearer ${token}`;
  return headers;
}

function parsePypiReleaseFile(item: unknown): null | PypiReleaseFile {
  if (!isRecord(item)) return null;
  const digests = isRecord(item["digests"]) ? item["digests"] : undefined;
  const sha256 =
    digests && typeof digests["sha256"] === "string"
      ? digests["sha256"]
      : undefined;
  return {
    ...(sha256 !== undefined && { digests: { sha256 } }),
    ...(typeof item["filename"] === "string" && { filename: item["filename"] }),
    ...(typeof item["packagetype"] === "string" && {
      packagetype: item["packagetype"],
    }),
    ...(typeof item["url"] === "string" && { url: item["url"] }),
    ...(typeof item["yanked"] === "boolean" && { yanked: item["yanked"] }),
  };
}

function parsePypiReleases(
  raw: Record<string, unknown>,
): Record<string, readonly PypiReleaseFile[]> {
  const parsed: Record<string, readonly PypiReleaseFile[]> = {};

  for (const [version, entries] of Object.entries(raw)) {
    if (!Array.isArray(entries)) continue;
    const files: PypiReleaseFile[] = [];

    for (const item of entries) {
      const file = parsePypiReleaseFile(item);
      if (file !== null) files.push(file);
    }

    parsed[version] = files;
  }

  return parsed;
}

async function pypiMetadata(
  packageName: string,
): Promise<Record<string, unknown>> {
  const data = await fetchHttpsJson(
    `https://pypi.org/pypi/${packageName}/json`,
  );

  if (!isRecord(data)) {
    throw new TypeError(`Invalid PyPI JSON for ${packageName}`);
  }

  return data;
}

function resolveGithubToken(): string {
  if (githubTokenCache.value !== undefined) return githubTokenCache.value;
  const environmentToken = (process.env["GITHUB_TOKEN"] ?? "").trim();

  if (environmentToken) {
    githubTokenCache.value = environmentToken;
    return environmentToken;
  }

  let resolved = "";

  try {
    const gh = findExecutable("gh");
    const result = runCommand(gh, ["auth", "token"], { check: false });
    resolved = result.status === 0 ? result.stdout.trim() : "";
  } catch {
    // gh unavailable; proceed unauthenticated.
  }

  githubTokenCache.value = resolved;
  return resolved;
}
