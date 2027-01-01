// Shared filesystem scanning, config validation, and loopback API helpers for
// media-audit and media-rm. Keeps media-graph.ts pure and isolates all I/O.

import * as SchemaGetter from "effect/SchemaGetter";
import {
  existsSync,
  lstatSync,
  readdirSync,
  readFileSync,
  realpathSync,
  statfsSync,
  writeFileSync,
} from "node:fs";
import path from "node:path";

import type { FileEntry, MediaSnapshot, TorrentInfo } from "./media-graph.ts";

import { isRecord } from "../ts-lib/guards.ts";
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

export const scanDirectoryFiles = (rootDirectory: string): FileEntry[] => {
  if (realpathSync(rootDirectory) !== rootDirectory) {
    throw new Error("noncanonical scan root");
  }

  const files: FileEntry[] = [];

  const stack: string[] = [normalizePosixPath(rootDirectory)];

  while (stack.length > 0) {
    const current = stack.pop();
    if (current === undefined) continue;

    for (const name of readdirSync(current)) {
      const fullPath = path.posix.join(current, name);
      const stat = lstatSync(fullPath);

      if (stat.isSymbolicLink() || !Number.isSafeInteger(stat.ino)) {
        throw new Error("unsupported file identity during media scan");
      }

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

const parseTorrent = (entry: unknown, seen: Set<string>): TorrentInfo => {
  if (!isRecord(entry)) throw new Error("invalid torrent");
  const hash = entry["hash"];
  const name = entry["name"];
  const contentPath = entry["content_path"];
  // A magnet without metadata has no files yet; "" normalizes to ".", which matches no absolute path.
  const isMetadataPending = contentPath === "" && entry["total_size"] === -1;

  if (
    typeof hash !== "string" ||
    typeof name !== "string" ||
    typeof contentPath !== "string" ||
    !(isMetadataPending || contentPath.startsWith("/")) ||
    contentPath.split("/").includes("..") ||
    !/^[0-9a-f]{6,64}$/i.test(hash) ||
    seen.has(hash)
  ) {
    throw new Error("incomplete torrent inventory");
  }

  seen.add(hash);
  return {
    amountLeft:
      typeof entry["amount_left"] === "number" ? entry["amount_left"] : -1,
    category: typeof entry["category"] === "string" ? entry["category"] : "",
    contentPath: normalizePosixPath(contentPath),
    hash,
    name,
    ratio: typeof entry["ratio"] === "number" ? entry["ratio"] : 0,
    size: typeof entry["size"] === "number" ? entry["size"] : 0,
    state: typeof entry["state"] === "string" ? entry["state"] : "",
  };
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

  const seen = new Set<string>();
  return parsed.map((entry) => parseTorrent(entry, seen));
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

// Resume only downloads this service stopped. An uncertain POST is never replayed as a start.
export const pressureAction = (
  available: number,
  reserve: number,
  state: string,
  isOwned: boolean,
): "start" | "stop" | undefined => {
  if (reserve <= 0) return undefined;

  if (
    available < reserve &&
    ["downloading", "metaDL", "queuedDL", "stalledDL"].includes(state)
  ) {
    return "stop";
  }

  if (isOwned && state === "stoppedDL" && available >= reserve * 1.25) {
    return "start";
  }

  return undefined;
};

const runPressureControl = async () => {
  const [directory, url, limit] = process.argv.slice(2);
  const state = process.env["STATE_DIRECTORY"];

  if (
    !directory ||
    !url ||
    !state ||
    !limit ||
    !Number.isSafeInteger(Number(limit))
  ) {
    process.exitCode = 2;
    return;
  }

  const { bavail, bsize } = statfsSync(directory);
  const ledger = path.join(state, "paused.json");

  const raw: unknown = existsSync(ledger)
    ? JSON.parse(readFileSync(ledger, "utf8"))
    : [];

  if (!Array.isArray(raw) || raw.some((x) => typeof x !== "string")) {
    throw new Error("invalid pressure ledger");
  }

  const torrents = await fetchTorrents(url);

  const paused = new Set<string>(
    raw.filter((h) =>
      torrents.some((t) => t.hash === h && t.state === "stoppedDL"),
    ),
  );

  for (const t of torrents) {
    const action = pressureAction(
      bavail * bsize,
      Number(limit),
      t.state,
      paused.has(t.hash),
    );

    if (!action) continue;

    const response = await fetch(url + "/api/v2/torrents/" + action, {
      body: new URLSearchParams({ hashes: t.hash }),
      method: "POST",
      signal: AbortSignal.timeout(5000),
    });

    if (!response.ok) throw new Error("qBittorrent pressure control failed");
    if (action === "stop") paused.add(t.hash);
    else paused.delete(t.hash);
  }

  writeFileSync(ledger, JSON.stringify([...paused]), {
    flush: true,
    mode: 0o600,
  });
};

if (import.meta.main) await runPressureControl();
