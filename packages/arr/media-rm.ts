// Safe manual media removal CLI: dry-run by default; with --apply removes a
// library item across its *arr daemon, deletes only torrents satisfying the
// zero-collateral inode invariant in qBittorrent, and clears Seerr state. Also
// supports --orphan-torrent <hash-or-name> for unlinked seeding torrents.

import { randomUUID } from "node:crypto";
import { appendFileSync, mkdirSync } from "node:fs";
import { readFile, realpath } from "node:fs/promises";
import { homedir } from "node:os";
import path from "node:path";
import { isDeepStrictEqual } from "node:util";

import { runCli } from "../ts-lib/cli.ts";
import { readSecretFile } from "../ts-lib/credentials.ts";
import { asRecords, isRecord } from "../ts-lib/guards.ts";
import { fromPromise, Result } from "../ts-lib/outcome.ts";
import {
  isPathAtOrInside,
  type MediaSnapshot,
  normalizePosixPath,
  type PathRemovalPlan,
  planOrphanTorrentRemoval,
  planPathRemoval,
  type TorrentInfo,
} from "./media-graph.ts";
import {
  collectSnapshot,
  deleteTorrents,
  formatBytes,
  loadMediaCliConfig,
  type MediaCliConfig,
  type MediaCliSeerrConfig,
} from "./media-io.ts";
import { ServarrClient } from "./servarr.ts";

interface ParsedFlags {
  configPath: string;
  isApply: boolean;
  isKeepingTorrents: boolean;
  isSkippingSeerr: boolean;
  orphanSelector?: string;
  targetPath?: string;
}

interface SeerrMatch {
  apiKey: string;
  id: number;
  mediaType: "movie" | "tv";
  url: string;
}

interface ServarrMatch {
  id: number;
  path: string;
  title: string;
  tmdbId?: number;
  tvdbId?: number;
}

const USAGE =
  "usage: media-rm <library-path> [--apply] [--keep-torrents] [--no-seerr]\n" +
  "       media-rm --orphan-torrent <hash-or-name> [--apply]";

const BOOLEAN_FLAGS: Readonly<
  Record<string, "isApply" | "isKeepingTorrents" | "isSkippingSeerr">
> = {
  "--apply": "isApply",
  "--keep-torrents": "isKeepingTorrents",
  "--no-seerr": "isSkippingSeerr",
};

const parseOptionTokens = (rest: readonly string[]) => {
  const state = {
    isApply: false,
    isKeepingTorrents: false,
    isSkippingSeerr: false,
    orphanSelector: undefined as string | undefined,
    targetPath: undefined as string | undefined,
  };

  for (let index = 0; index < rest.length; index += 1) {
    const token = rest[index];
    if (token === undefined) continue;
    const flagKey = BOOLEAN_FLAGS[token];

    if (flagKey !== undefined) {
      state[flagKey] = true;
      continue;
    }

    if (token === "--orphan-torrent") {
      const next = rest[index + 1];
      if (next === undefined || next.startsWith("--")) return;
      state.orphanSelector = next;
      index += 1;
      continue;
    }

    if (token.startsWith("-") || state.targetPath !== undefined) {
      return;
    }

    state.targetPath = token;
  }

  return state;
};

const parseFlags = (argv: readonly string[]): ParsedFlags | undefined => {
  const [configPath, ...rest] = argv;
  if (configPath === undefined) return undefined;
  const state = parseOptionTokens(rest);
  if (state === undefined) return undefined;

  if (
    (state.targetPath === undefined) ===
    (state.orphanSelector === undefined)
  ) {
    return undefined;
  }

  return {
    configPath,
    isApply: state.isApply,
    isKeepingTorrents: state.isKeepingTorrents,
    isSkippingSeerr: state.isSkippingSeerr,
    ...(state.orphanSelector !== undefined && {
      orphanSelector: state.orphanSelector,
    }),
    ...(state.targetPath !== undefined && { targetPath: state.targetPath }),
  };
};

export const readSeerrApiKey = async (
  settingsPath: string,
): Promise<string | undefined> => {
  const read = await fromPromise(readFile(settingsPath, "utf8"));

  if (Result.isFailure(read)) {
    const code = isRecord(read.failure) ? read.failure["code"] : undefined;
    if (code === "ENOENT") return undefined;
    const hint = code === "EACCES" ? " (run via `su -`)" : "";
    throw new Error(`cannot read Seerr settings ${settingsPath}${hint}`, {
      cause: read.failure,
    });
  }

  const parsed: unknown = JSON.parse(read.success);

  return !isRecord(parsed) ||
    !isRecord(parsed["main"]) ||
    typeof parsed["main"]["apiKey"] !== "string" ||
    parsed["main"]["apiKey"] === ""
    ? undefined
    : parsed["main"]["apiKey"];
};

const matchSeerrItem = (
  items: readonly Record<string, unknown>[],
  mediaType: "movie" | "tv",
  tmdbId: number | undefined,
  tvdbId: number | undefined,
): number | undefined => {
  for (const item of items) {
    if (item["mediaType"] !== mediaType) continue;
    const id = item["id"];
    if (typeof id !== "number" || !Number.isSafeInteger(id)) continue;
    const isMatchesTmdb = tmdbId !== undefined && item["tmdbId"] === tmdbId;
    const isMatchesTvdb = tvdbId !== undefined && item["tvdbId"] === tvdbId;
    if (isMatchesTmdb || isMatchesTvdb) return id;
  }

  return undefined;
};

const findSeerrMedia = async (
  seerr: MediaCliSeerrConfig,
  mediaType: "movie" | "tv",
  tmdbId: number | undefined,
  tvdbId: number | undefined,
): Promise<SeerrMatch | undefined> => {
  if (tmdbId === undefined && tvdbId === undefined) return undefined;
  const apiKey = await readSeerrApiKey(seerr.settingsPath);

  if (apiKey === undefined) {
    throw new Error(
      "Seerr unavailable. Use --no-seerr only to skip explicitly.",
    );
  }

  const id = await lookupSeerrPages(
    async (skip, pageSize) => {
      const url = `${seerr.url}/api/v1/media?take=${String(pageSize)}&skip=${String(skip)}`;

      const response = await fetch(url, {
        headers: { "X-Api-Key": apiKey },
        redirect: "error",
        signal: AbortSignal.timeout(10_000),
      });

      if (!response.ok) {
        throw new Error("Seerr lookup HTTP " + String(response.status));
      }

      return response.json();
    },
    mediaType,
    tmdbId,
    tvdbId,
  );

  return id === undefined
    ? undefined
    : { apiKey, id, mediaType, url: seerr.url };
};

const recordSeerrIds = (
  results: ReturnType<typeof asRecords>,
  seen: Set<number>,
) => {
  for (const item of results) {
    const id = item["id"];

    if (typeof id !== "number" || !Number.isSafeInteger(id) || seen.has(id)) {
      throw new Error("invalid or repeated Seerr ID");
    }

    seen.add(id);
  }
};

export const lookupSeerrPages = async (
  getPage: (skip: number, take: number) => Promise<unknown>,
  mediaType: "movie" | "tv",
  tmdbId?: number,
  tvdbId?: number,
) => {
  const pageSize = 100;
  const seen = new Set<number>();

  for (let page = 0; page < 1000; page++) {
    const parsed = await getPage(seen.size, pageSize);

    if (!isRecord(parsed) || !Array.isArray(parsed["results"])) {
      throw new Error("invalid Seerr page");
    }

    const results = asRecords(parsed["results"]);

    if (results.length !== parsed["results"].length) {
      throw new Error("invalid Seerr record");
    }

    recordSeerrIds(results, seen);

    const matchedId = matchSeerrItem(results, mediaType, tmdbId, tvdbId);

    if (matchedId !== undefined) {
      return matchedId;
    }

    const info = parsed["pageInfo"];

    if (
      isRecord(info) &&
      typeof info["results"] === "number" &&
      info["results"] > seen.size
    ) {
      if (results.length === 0) throw new Error("incomplete Seerr page");

      continue;
    }

    if (results.length < pageSize) return;
  }

  throw new Error("Seerr lookup limit reached");
};

const deleteSeerrMedia = async (match: SeerrMatch): Promise<void> => {
  const url = `${match.url}/api/v1/media/${String(match.id)}`;

  const response = await fetch(url, {
    headers: { "X-Api-Key": match.apiKey },
    method: "DELETE",
    signal: AbortSignal.timeout(10_000),
  });

  if (!response.ok && response.status !== 404) {
    throw new Error(`DELETE ${url} -> HTTP ${String(response.status)}`);
  }
};

const titleOfItem = (
  item: Record<string, unknown>,
  fallback: string,
): string => {
  for (const field of ["title", "artistName", "authorName"] as const) {
    const value = item[field];
    if (typeof value === "string" && value !== "") return value;
  }

  return fallback;
};

const toServarrMatch = (
  item: Record<string, unknown>,
  itemPath: string,
): ServarrMatch | undefined => {
  const id = item["id"];
  if (typeof id !== "number") return undefined;

  const tmdbId =
    typeof item["tmdbId"] === "number" ? item["tmdbId"] : undefined;

  const tvdbId =
    typeof item["tvdbId"] === "number" ? item["tvdbId"] : undefined;

  return {
    id,
    path: itemPath,
    title: titleOfItem(item, itemPath),
    ...(tmdbId !== undefined && { tmdbId }),
    ...(tvdbId !== undefined && { tvdbId }),
  };
};

const findServarrItem = async (
  client: ServarrClient,
  endpoint: string,
  targetPath: string,
): Promise<ServarrMatch> => {
  const items = asRecords(await client.req("GET", endpoint));
  const normalizedTarget = normalizePosixPath(targetPath);

  const matches = items.filter(
    (item) =>
      typeof item["path"] === "string" &&
      normalizePosixPath(item["path"]) === normalizedTarget,
  );

  if (matches.length > 1) throw new Error("ambiguous library item");

  for (const item of matches) {
    const rawPath = item["path"];
    if (typeof rawPath !== "string") continue;
    const itemPath = normalizePosixPath(rawPath);
    if (itemPath !== normalizedTarget) continue;
    const match = toServarrMatch(item, itemPath);
    if (match !== undefined) return match;
  }

  const parent = items.find((item) => {
    const rawPath = item["path"];
    return typeof rawPath === "string"
      ? normalizedTarget.startsWith(`${normalizePosixPath(rawPath)}/`)
      : false;
  });

  if (parent !== undefined && typeof parent["path"] === "string") {
    throw new Error(
      `target is inside an Arr item rather than its root folder; pass "${normalizePosixPath(parent["path"])}" to remove the whole item`,
    );
  }

  throw new Error(
    `no ${endpoint} entry matches "${normalizedTarget}" (refusing to delete untracked path)`,
  );
};

const resolveMediaType = (app: string): "movie" | "tv" | undefined => {
  if (app === "radarr") return "movie";
  if (app === "sonarr") return "tv";
  return undefined;
};

const printPathPlan = (
  flags: ParsedFlags,
  plan: PathRemovalPlan,
  servarrItem: ServarrMatch,
  torrentsToDelete: readonly TorrentInfo[],
  seerrMatch: SeerrMatch | undefined,
): void => {
  const mode = flags.isApply ? "APPLY" : "DRY-RUN";

  const seerrLabel =
    seerrMatch === undefined
      ? "none"
      : `id=${String(seerrMatch.id)} (${seerrMatch.mediaType})`;

  const reclaimed = plan.reclaimedBytes;

  console.log(
    `${mode} remove: [${plan.app}] ${servarrItem.title} (id=${String(servarrItem.id)}, path=${plan.targetPath})`,
  );
  console.log(`Library files: ${String(plan.targetFileCount)}`);
  console.log(
    `qBittorrent torrents to delete (${String(torrentsToDelete.length)}):`,
  );

  for (const torrent of torrentsToDelete) {
    console.log(
      `  - ${torrent.hash.slice(0, 10)} (${formatBytes(torrent.size)}) ${torrent.name}`,
    );
  }

  if (plan.keptSharedTorrents.length > 0) {
    console.log(
      `Shared torrents KEPT (${String(plan.keptSharedTorrents.length)}, still referenced by other library files):`,
    );

    for (const shared of plan.keptSharedTorrents) {
      console.log(
        `  - ${shared.torrent.hash.slice(0, 10)} ${shared.torrent.name} -> kept by ${shared.keptLibraryPaths.slice(0, 3).join(", ")}`,
      );
    }
  }

  console.log(`Seerr record: ${seerrLabel}`);
  console.log(`Estimated logical bytes released: ${formatBytes(reclaimed)}`);
};

const journalDirectory = () =>
  path.join(
    process.env["XDG_STATE_HOME"] || path.join(homedir(), ".local/state"),
    "media-rm",
  );

export const journal = (intent: object) => {
  const directory = journalDirectory();
  mkdirSync(directory, { mode: 0o700, recursive: true });
  const file = path.join(directory, randomUUID() + ".jsonl");
  console.log("Removal record: " + file);

  const record = (event: object) =>
    appendFileSync(file, JSON.stringify(event) + "\n", {
      flush: true,
      mode: 0o600,
    });

  record(intent);

  return async (step: string, perform: () => Promise<void>) => {
    record({ pending: step });
    await perform();
    record({ accepted: step });
  };
};

const contentIdentity = (s: MediaSnapshot, roots: string[]) =>
  s.files
    .filter((f) => roots.some((root) => isPathAtOrInside(f.path, root)))
    .map(({ dev, ino, path, size }) => ({ dev, ino, path, size }))
    .toSorted((a, b) => a.path.localeCompare(b.path));

const guard = (a: unknown, b: unknown) => {
  if (!isDeepStrictEqual(a, b)) {
    throw new Error("removal identity changed, stopping");
  }
};

export const verifyManifest = async (
  url: string,
  snapshot: MediaSnapshot,
  torrent: TorrentInfo,
) => {
  const response = await fetch(
    url + "/api/v2/torrents/files?hash=" + encodeURIComponent(torrent.hash),
    { redirect: "error", signal: AbortSignal.timeout(10_000) },
  );

  if (!response.ok) throw new Error("cannot verify qBittorrent manifest");
  const manifest: unknown = await response.json();
  const files = contentIdentity(snapshot, [torrent.contentPath]);

  if (
    !Array.isArray(manifest) ||
    manifest.length === 0 ||
    manifest.length !== files.length
  ) {
    throw new Error("incomplete torrent manifest");
  }

  const observed = new Map(files.map((f) => [f.path, f.size]));

  for (const row of manifest) {
    if (
      !isRecord(row) ||
      typeof row["name"] !== "string" ||
      row["progress"] !== 1 ||
      typeof row["size"] !== "number"
    ) {
      throw new Error("incomplete torrent file");
    }

    const name = row["name"];

    if (
      path.isAbsolute(name) ||
      name.split("/").some((p) => !p || p === "." || p === "..")
    ) {
      throw new Error("unsafe torrent file");
    }

    const candidates = [
      path.join(path.dirname(torrent.contentPath), name),
      path.join(torrent.contentPath, name),
    ].filter((p) => observed.get(p) === row["size"]);

    if (candidates.length !== 1) {
      throw new Error("torrent file identity mismatch");
    }

    observed.delete(candidates[0]!);
  }

  if (observed.size > 0) throw new Error("unowned files in torrent directory");
};

const removeVerified = async (
  config: MediaCliConfig,
  original: MediaSnapshot,
  torrents: TorrentInfo[],
) => {
  if (torrents.length === 0) return;
  const current = await collectSnapshot(config);

  for (const t of torrents) {
    const check = planOrphanTorrentRemoval(current, t.hash);
    if (!check.ok) throw new Error(check.error);
    await verifyManifest(config.qbittorrentUrl, current, t);
    guard(check.plan.torrent.hash, t.hash);
    guard(check.plan.torrent.contentPath, t.contentPath);
    guard(
      contentIdentity(original, [t.contentPath]),
      contentIdentity(current, [t.contentPath]),
    );
  }

  await deleteTorrents(
    config.qbittorrentUrl,
    torrents.map((t) => t.hash),
  );
};

const runOrphanRemoval = async (
  config: MediaCliConfig,
  selector: string,
  isApply: boolean,
): Promise<void> => {
  const snapshot = await collectSnapshot(config);
  const result = planOrphanTorrentRemoval(snapshot, selector);

  if (!result.ok) {
    throw new Error(result.error);
  }

  const { reclaimedBytes, torrent } = result.plan;
  await verifyManifest(config.qbittorrentUrl, snapshot, torrent);
  const mode = isApply ? "APPLY" : "DRY-RUN";
  console.log(
    `${mode} orphan torrent: ${torrent.hash.slice(0, 10)} (${formatBytes(torrent.size)}) ${torrent.name}`,
  );
  console.log(
    `Estimated logical bytes released: ${formatBytes(reclaimedBytes)}`,
  );

  if (!isApply) {
    console.log("Re-run with --apply to delete torrent and files.");
    return;
  }

  await journal({ hashes: [torrent.hash] })("torrent", () =>
    removeVerified(config, snapshot, [torrent]),
  );
  console.log("qBittorrent accepted the deletion request.");
};

const resolveCanonicalPath = async (rawTargetPath: string): Promise<string> => {
  const resolved = await fromPromise(realpath(rawTargetPath));

  if (Result.isFailure(resolved)) {
    throw new Error(`target path does not exist: ${rawTargetPath}`, {
      cause: resolved.failure,
    });
  }

  return normalizePosixPath(resolved.success);
};

const runPathRemoval = async (
  config: MediaCliConfig,
  flags: ParsedFlags,
  rawTargetPath: string,
): Promise<void> => {
  const canonicalPath = await resolveCanonicalPath(rawTargetPath);

  if (
    path.resolve(rawTargetPath) !== canonicalPath ||
    rawTargetPath.split("/").includes("..")
  ) {
    throw new Error("use the canonical library path");
  }

  const snapshot = await collectSnapshot(config);

  const result = planPathRemoval(
    snapshot,
    canonicalPath,
    flags.isKeepingTorrents,
  );

  if (!result.ok) {
    throw new Error(result.error);
  }

  const { plan } = result;
  const appConfig = config.apps[plan.app];

  if (appConfig === undefined) {
    throw new Error(`missing app config for ${plan.app}`);
  }

  const apiKey = readSecretFile(appConfig.apiKeyFile, {
    eaccesHint: " (run via su -)",
    label: plan.app,
  });

  const client = new ServarrClient(appConfig.url, appConfig.apiVersion, apiKey);

  const servarrItem = await findServarrItem(
    client,
    appConfig.itemEndpoint,
    plan.targetPath,
  );

  const mediaType = resolveMediaType(plan.app);

  const shouldCheckSeerr =
    !flags.isSkippingSeerr &&
    mediaType !== undefined &&
    config.seerr !== undefined;

  const seerrMatch =
    shouldCheckSeerr && mediaType !== undefined && config.seerr !== undefined
      ? await findSeerrMedia(
          config.seerr,
          mediaType,
          servarrItem.tmdbId,
          servarrItem.tvdbId,
        )
      : undefined;

  const torrentsToDelete = flags.isKeepingTorrents ? [] : plan.deleteTorrents;

  for (const torrent of torrentsToDelete) {
    await verifyManifest(config.qbittorrentUrl, snapshot, torrent);
  }

  printPathPlan(flags, plan, servarrItem, torrentsToDelete, seerrMatch);

  if (!flags.isApply) {
    console.log("Re-run with --apply to execute.");
    return;
  }

  const roots = [canonicalPath, ...torrentsToDelete.map((t) => t.contentPath)];
  const current = await collectSnapshot(config);

  const checked = planPathRemoval(
    current,
    canonicalPath,
    flags.isKeepingTorrents,
  );

  if (!checked.ok) throw new Error(checked.error);
  const hashes = torrentsToDelete.map((t) => t.hash);
  guard(
    hashes,
    checked.plan.deleteTorrents.map((t) => t.hash),
  );
  guard(contentIdentity(snapshot, roots), contentIdentity(current, roots));
  guard(
    servarrItem,
    await findServarrItem(client, appConfig.itemEndpoint, canonicalPath),
  );

  for (const torrent of torrentsToDelete) {
    await verifyManifest(config.qbittorrentUrl, current, torrent);
  }

  const step = journal({
    app: plan.app,
    hashes,
    itemId: servarrItem.id,
    seerrId: seerrMatch?.id,
  });

  await step("library", async () => {
    await client.req(
      "DELETE",
      `${appConfig.itemEndpoint}/${String(servarrItem.id)}?deleteFiles=true`,
    );
  });

  if (hashes.length > 0) {
    await step("torrents", () =>
      removeVerified(config, snapshot, torrentsToDelete),
    );
  }

  if (
    seerrMatch !== undefined &&
    mediaType !== undefined &&
    config.seerr !== undefined
  ) {
    const freshMatch = await findSeerrMedia(
      config.seerr,
      mediaType,
      servarrItem.tmdbId,
      servarrItem.tvdbId,
    );

    guard(freshMatch?.id, seerrMatch.id);
    await step("seerr", () => deleteSeerrMedia(seerrMatch));
  }

  console.log("Removal requests accepted.");
};

// Recovery deliberately has no write path. Never replay an ambiguous remote action.
export const recoveryReport = (rows: unknown[], snapshot: MediaSnapshot) => {
  const [intent, ...events] = rows;

  if (
    !isRecord(intent) ||
    !Array.isArray(intent["hashes"]) ||
    !events.every(isRecord)
  ) {
    throw new Error("invalid recovery record");
  }

  const steps = events.map((entry) => entry["accepted"] ?? entry["pending"]);
  const last = events.at(-1);
  return {
    accepted: events.flatMap((entry) =>
      typeof entry["accepted"] === "string" ? [entry["accepted"]] : [],
    ),
    app: intent["app"],
    itemId: intent["itemId"],
    seerrId: intent["seerrId"],
    torrents: intent["hashes"].map((hash: unknown) => {
      if (typeof hash !== "string" || !/^[a-f0-9]{6,64}$/i.test(hash)) {
        throw new Error("invalid recovery hash");
      }

      if (snapshot.torrents.every((t) => t.hash !== hash)) {
        return { hash, status: "absent" };
      }

      const result = planOrphanTorrentRemoval(snapshot, hash);
      return {
        hash,
        status: result.ok ? "review fresh dry-run" : "protected or incomplete",
      };
    }),
    uncertain:
      last?.["pending"] ?? (steps.length > 0 ? "none" : "no request recorded"),
  };
};

export const main = async (): Promise<void> => {
  if (process.argv[3] === "--recover") {
    const configPath = process.argv[2],
      id = process.argv[4];

    if (
      !configPath ||
      !id ||
      process.argv.length !== 5 ||
      !/^[a-f0-9-]{36}\.jsonl$/.test(id)
    ) {
      throw new Error("usage: media-rm --recover <record.jsonl>");
    }

    const data = await readFile(path.join(journalDirectory(), id), "utf8");

    const report = recoveryReport(
      data
        .trimEnd()
        .split("\n")
        .map((line) => JSON.parse(line) as unknown),
      await collectSnapshot(loadMediaCliConfig(configPath)),
    );

    console.log(JSON.stringify(report, null, 2));
    return;
  }

  const flags = parseFlags(process.argv.slice(2));

  if (flags === undefined) {
    console.error(USAGE);
    process.exitCode = 2;
    return;
  }

  const config = loadMediaCliConfig(flags.configPath);

  if (flags.orphanSelector !== undefined) {
    await runOrphanRemoval(config, flags.orphanSelector, flags.isApply);
  } else if (flags.targetPath !== undefined) {
    await runPathRemoval(config, flags, flags.targetPath);
  }
};

if (import.meta.main) {
  await runCli("media-rm", main);
}
