// Safe manual media removal CLI: dry-run by default; with --apply removes a
// library item across its *arr daemon, deletes only torrents satisfying the
// zero-collateral inode invariant in qBittorrent, and clears Seerr state. Also
// supports --orphan-torrent <hash-or-name> for unlinked seeding torrents.

import { readFile, realpath } from "node:fs/promises";

import { runCli } from "../ts-lib/cli.ts";
import { readSecretFile } from "../ts-lib/credentials.ts";
import { asRecords, isRecord } from "../ts-lib/guards.ts";
import { fromPromise, Result } from "../ts-lib/outcome.ts";
import {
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

const readSeerrApiKey = async (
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
  if (apiKey === undefined) return undefined;
  const pageSize = 100;

  for (let skip = 0; skip < 10_000; skip += pageSize) {
    const url = `${seerr.url}/api/v1/media?take=${String(pageSize)}&skip=${String(skip)}`;

    const response = await fetch(url, {
      headers: { "X-Api-Key": apiKey },
      signal: AbortSignal.timeout(10_000),
    });

    if (!response.ok) {
      throw new Error(`GET ${url} -> HTTP ${String(response.status)}`);
    }

    const parsed: unknown = await response.json();
    const results = isRecord(parsed) ? asRecords(parsed["results"]) : [];
    const matchedId = matchSeerrItem(results, mediaType, tmdbId, tvdbId);

    if (matchedId !== undefined) {
      return { apiKey, id: matchedId, mediaType, url: seerr.url };
    }

    if (results.length < pageSize) break;
  }

  return undefined;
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

  for (const item of items) {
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

  const reclaimed = flags.isKeepingTorrents ? 0 : plan.reclaimedBytes;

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
  console.log(`Estimated disk space freed: ${formatBytes(reclaimed)}`);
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
  const mode = isApply ? "APPLY" : "DRY-RUN";
  console.log(
    `${mode} orphan torrent: ${torrent.hash.slice(0, 10)} (${formatBytes(torrent.size)}) ${torrent.name}`,
  );
  console.log(`Reclaimed disk space: ${formatBytes(reclaimedBytes)}`);

  if (!isApply) {
    console.log("Re-run with --apply to delete torrent and files.");
    return;
  }

  await deleteTorrents(config.qbittorrentUrl, [torrent.hash]);
  console.log("Deleted orphan torrent and files from qBittorrent.");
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
  const snapshot = await collectSnapshot(config);
  const result = planPathRemoval(snapshot, canonicalPath);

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

  printPathPlan(flags, plan, servarrItem, torrentsToDelete, seerrMatch);

  if (!flags.isApply) {
    console.log("Re-run with --apply to execute.");
    return;
  }

  await client.req(
    "DELETE",
    `${appConfig.itemEndpoint}/${String(servarrItem.id)}?deleteFiles=true`,
  );
  await deleteTorrents(
    config.qbittorrentUrl,
    torrentsToDelete.map((torrent) => torrent.hash),
  );

  if (seerrMatch !== undefined) {
    await deleteSeerrMedia(seerrMatch);
  }

  console.log("Removal complete.");
};

export const main = async (): Promise<void> => {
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
