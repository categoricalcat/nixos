// Shared filesystem scanning, config validation, and loopback API helpers for
// media-audit and media-rm. Keeps media-graph.ts pure and isolates all I/O.

import * as SchemaGetter from "effect/SchemaGetter";
import { lstatSync, readdirSync, readFileSync } from "node:fs";
import path from "node:path";

import type { FileEntry, MediaSnapshot, TorrentInfo } from "./media-graph.ts";

import { isRecord } from "../ts-lib/guards.ts";
import { fromThrowable, Result } from "../ts-lib/outcome.ts";
import {
  decodeOrThrow,
  NonEmptyString,
  Schema,
  WithoutTrailingSlashes,
} from "../ts-lib/schema.ts";
import { stripTrailingSlashes } from "../ts-lib/strings.ts";
import { normalizePosixPath } from "./media-graph.ts";

const endpoint = NonEmptyString.pipe(WithoutTrailingSlashes);

const directory = NonEmptyString.pipe(
  Schema.decode({
    decode: SchemaGetter.transform(normalizePosixPath),
    encode: SchemaGetter.passthrough(),
  }),
);

const MediaApp = Schema.Struct({
  apiKeyFile: NonEmptyString,
  apiVersion: NonEmptyString,
  itemEndpoint: Schema.Literals(["artist", "author", "movie", "series"]),
  rootFolder: directory,
  url: endpoint,
});

const Seerr = Schema.Struct({ settingsPath: NonEmptyString, url: endpoint });

const MediaLibrary = Schema.Struct({
  app: Schema.optionalKey(NonEmptyString),
  name: NonEmptyString,
  path: directory,
});

const MediaConfig = Schema.Struct({
  apps: Schema.Record(Schema.String, MediaApp).check(
    Schema.makeFilter((apps) =>
      Object.keys(apps).length > 0 ? undefined : "missing apps",
    ),
  ),
  downloadsCompleteDir: directory,
  downloadsSoulseekDir: directory,
  libraries: Schema.Array(MediaLibrary).check(Schema.isMinLength(1)),
  mediaDir: directory,
  qbittorrentUrl: endpoint,
  seerr: Schema.optionalKey(Seerr),
});

export type MediaCliConfig = typeof MediaConfig.Type;
export type MediaCliSeerrConfig = typeof Seerr.Type;

export const parseMediaCliConfig = (value: unknown): MediaCliConfig =>
  decodeOrThrow(MediaConfig, value, "invalid media CLI config");

export const loadMediaCliConfig = (configPath: string): MediaCliConfig => {
  const parsed: unknown = JSON.parse(readFileSync(configPath, "utf8"));
  return parseMediaCliConfig(parsed);
};

const readDirectoryNames = (directory: string): string[] => {
  const read = fromThrowable(() => readdirSync(directory));
  if (Result.isSuccess(read)) return read.success;
  const code = isRecord(read.failure) ? read.failure["code"] : undefined;
  if (code === "ENOENT" || code === "ENOTDIR") return [];
  throw read.failure;
};

const safeLstat = (filePath: string) => {
  const stat = fromThrowable(() => lstatSync(filePath));
  return Result.isSuccess(stat) ? stat.success : undefined;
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
