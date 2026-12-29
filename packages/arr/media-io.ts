// Shared filesystem scanning, config validation, and loopback API helpers for
// media-audit and media-rm. Keeps media-graph.ts pure and isolates all I/O.

import { lstatSync, readdirSync, readFileSync } from "node:fs";
import path from "node:path";

import type {
  FileEntry,
  LibraryRoot,
  MediaSnapshot,
  TorrentInfo,
} from "./media-graph.ts";

import { stripTrailingSlashes } from "./fields.ts";
import { isRecord } from "./guards.ts";
import { normalizePosixPath } from "./media-graph.ts";
import { fromThrowable } from "./outcome.ts";

export type ItemEndpoint = "artist" | "author" | "movie" | "series";

export interface MediaCliAppConfig {
  apiKeyFile: string;
  apiVersion: string;
  itemEndpoint: ItemEndpoint;
  rootFolder: string;
  url: string;
}

export interface MediaCliConfig {
  apps: Record<string, MediaCliAppConfig>;
  downloadsCompleteDir: string;
  downloadsSoulseekDir: string;
  libraries: readonly LibraryRoot[];
  mediaDir: string;
  qbittorrentUrl: string;
  seerr?: MediaCliSeerrConfig;
}

export interface MediaCliSeerrConfig {
  settingsPath: string;
  url: string;
}

const VALID_ENDPOINTS = new Set<string>([
  "artist",
  "author",
  "movie",
  "series",
]);

const requireString = (
  record: Record<string, unknown>,
  key: string,
  context: string,
): string => {
  const value = record[key];

  if (typeof value !== "string" || value === "") {
    throw new Error(`invalid ${context}.${key}: expected non-empty string`);
  }

  return value;
};

const parseAppConfig = (name: string, value: unknown): MediaCliAppConfig => {
  const context = `apps.${name}`;

  if (!isRecord(value)) {
    throw new Error(`invalid ${context}: expected object`);
  }

  const itemEndpoint = requireString(value, "itemEndpoint", context);

  if (!VALID_ENDPOINTS.has(itemEndpoint)) {
    throw new Error(`invalid ${context}.itemEndpoint: ${itemEndpoint}`);
  }

  return {
    apiKeyFile: requireString(value, "apiKeyFile", context),
    apiVersion: requireString(value, "apiVersion", context),
    itemEndpoint: itemEndpoint as ItemEndpoint,
    rootFolder: normalizePosixPath(requireString(value, "rootFolder", context)),
    url: stripTrailingSlashes(requireString(value, "url", context)),
  };
};

const parseLibraryRoot = (value: unknown, index: number): LibraryRoot => {
  const context = `libraries[${String(index)}]`;

  if (!isRecord(value)) {
    throw new Error(`invalid ${context}: expected object`);
  }

  const app = value["app"];

  if (app !== undefined && (typeof app !== "string" || app === "")) {
    throw new Error(`invalid ${context}.app: expected non-empty string`);
  }

  return {
    ...(typeof app === "string" && { app }),
    name: requireString(value, "name", context),
    path: normalizePosixPath(requireString(value, "path", context)),
  };
};

export const parseMediaCliConfig = (value: unknown): MediaCliConfig => {
  if (!isRecord(value)) {
    throw new Error("invalid media CLI config: expected object");
  }

  const rawApps = value["apps"];

  if (!isRecord(rawApps) || Object.keys(rawApps).length === 0) {
    throw new Error("invalid media CLI config: missing apps");
  }

  const apps: Record<string, MediaCliAppConfig> = {};

  for (const [name, entry] of Object.entries(rawApps)) {
    apps[name] = parseAppConfig(name, entry);
  }

  const rawLibraries = value["libraries"];

  if (!Array.isArray(rawLibraries) || rawLibraries.length === 0) {
    throw new Error("invalid media CLI config: missing libraries");
  }

  const libraries = rawLibraries.map((entry, index) =>
    parseLibraryRoot(entry, index),
  );

  const rawSeerr = value["seerr"];
  let seerr: MediaCliSeerrConfig | undefined;

  if (rawSeerr !== undefined) {
    if (!isRecord(rawSeerr)) {
      throw new Error("invalid media CLI config: seerr must be object");
    }

    seerr = {
      settingsPath: requireString(rawSeerr, "settingsPath", "seerr"),
      url: stripTrailingSlashes(requireString(rawSeerr, "url", "seerr")),
    };
  }

  return {
    apps,
    downloadsCompleteDir: normalizePosixPath(
      requireString(value, "downloadsCompleteDir", "config"),
    ),
    downloadsSoulseekDir: normalizePosixPath(
      requireString(value, "downloadsSoulseekDir", "config"),
    ),
    libraries,
    mediaDir: normalizePosixPath(requireString(value, "mediaDir", "config")),
    qbittorrentUrl: stripTrailingSlashes(
      requireString(value, "qbittorrentUrl", "config"),
    ),
    ...(seerr !== undefined && { seerr }),
  };
};

export const loadMediaCliConfig = (configPath: string): MediaCliConfig => {
  const parsed: unknown = JSON.parse(readFileSync(configPath, "utf8"));
  return parseMediaCliConfig(parsed);
};

export const readSecretFile = (secretPath: string, label: string): string => {
  const read = fromThrowable(() => readFileSync(secretPath, "utf8"));

  if (!read.ok) {
    const code = isRecord(read.error) ? String(read.error["code"] ?? "") : "";
    const hint = code === "EACCES" ? " (run via `su -`)" : "";
    throw new Error(`cannot read ${label} credential ${secretPath}${hint}`, {
      cause: read.error,
    });
  }

  let raw = read.value;

  if (raw.endsWith("\n")) raw = raw.slice(0, -1);
  if (raw.endsWith("\r")) raw = raw.slice(0, -1);

  if (raw === "" || raw.includes("\n") || raw.includes("\r")) {
    throw new Error(`invalid ${label} credential in ${secretPath}`);
  }

  return raw;
};

const readDirectoryNames = (directory: string): string[] => {
  const read = fromThrowable(() => readdirSync(directory));
  if (read.ok) return read.value;
  const code = isRecord(read.error) ? read.error["code"] : undefined;
  if (code === "ENOENT" || code === "ENOTDIR") return [];
  throw read.error;
};

const safeLstat = (filePath: string) => {
  const stat = fromThrowable(() => lstatSync(filePath));
  return stat.ok ? stat.value : undefined;
};

export const scanDirectoryFiles = (rootDirectory: string): FileEntry[] => {
  const files: FileEntry[] = [];
  const stack: string[] = [normalizePosixPath(rootDirectory)];

  while (stack.length > 0) {
    const current = stack.pop();
    if (current === undefined) continue;

    for (const name of readDirectoryNames(current)) {
      const fullPath = path.posix.join(current, name);
      const stat = safeLstat(fullPath);
      if (stat === undefined || stat.isSymbolicLink()) continue;

      if (stat.isDirectory()) {
        stack.push(fullPath);
      } else if (stat.isFile()) {
        files.push({
          dev: stat.dev,
          ino: stat.ino,
          nlink: stat.nlink,
          path: fullPath,
          size: stat.size,
        });
      }
    }
  }

  return files;
};

export const fetchTorrents = async (
  qbittorrentUrl: string,
): Promise<TorrentInfo[]> => {
  const url = `${stripTrailingSlashes(qbittorrentUrl)}/api/v2/torrents/info`;
  const response = await fetch(url, { signal: AbortSignal.timeout(10_000) });

  if (!response.ok) {
    throw new Error(`GET ${url} -> HTTP ${String(response.status)}`);
  }

  const parsed: unknown = await response.json();

  if (!Array.isArray(parsed)) {
    throw new TypeError(`GET ${url} returned non-array payload`);
  }

  const torrents: TorrentInfo[] = [];

  for (const entry of parsed) {
    if (!isRecord(entry)) continue;
    const hash = entry["hash"];
    const name = entry["name"];
    const contentPath = entry["content_path"];

    if (
      typeof hash !== "string" ||
      typeof name !== "string" ||
      typeof contentPath !== "string"
    ) {
      continue;
    }

    torrents.push({
      category: typeof entry["category"] === "string" ? entry["category"] : "",
      contentPath: normalizePosixPath(contentPath),
      hash,
      name,
      ratio: typeof entry["ratio"] === "number" ? entry["ratio"] : 0,
      size: typeof entry["size"] === "number" ? entry["size"] : 0,
      state: typeof entry["state"] === "string" ? entry["state"] : "",
    });
  }

  return torrents;
};

export const deleteTorrents = async (
  qbittorrentUrl: string,
  hashes: readonly string[],
): Promise<void> => {
  if (hashes.length === 0) return;
  const url = `${stripTrailingSlashes(qbittorrentUrl)}/api/v2/torrents/delete`;

  const body = new URLSearchParams({
    deleteFiles: "true",
    hashes: hashes.join("|"),
  });

  const response = await fetch(url, {
    body: body.toString(),
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    method: "POST",
    signal: AbortSignal.timeout(15_000),
  });

  if (response.ok) return;
  const text = await response.text();
  throw new Error(
    `POST ${url} -> HTTP ${String(response.status)}: ${text.slice(0, 300)}`,
  );
};

export const collectSnapshot = async (
  config: MediaCliConfig,
): Promise<MediaSnapshot> => {
  const scanRoots = new Set<string>([
    config.downloadsCompleteDir,
    config.downloadsSoulseekDir,
    ...config.libraries.map((library) => library.path),
  ]);

  const files: FileEntry[] = [];

  for (const root of scanRoots) {
    files.push(...scanDirectoryFiles(root));
  }

  const torrents = await fetchTorrents(config.qbittorrentUrl);
  return {
    downloadsCompleteDir: config.downloadsCompleteDir,
    downloadsSoulseekDir: config.downloadsSoulseekDir,
    files,
    libraries: config.libraries,
    torrents,
  };
};

export const formatBytes = (bytes: number): string => {
  const units = ["B", "KiB", "MiB", "GiB", "TiB"] as const;
  let value = bytes;
  let unitIndex = 0;

  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex += 1;
  }

  const unit = units[unitIndex] ?? "B";
  return unitIndex === 0
    ? `${String(value)} ${unit}`
    : `${value.toFixed(2)} ${unit}`;
};
