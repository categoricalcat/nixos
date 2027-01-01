// Read-only media hardlink and torrent auditor: scans /persist/media via lstat
// and queries loopback qBittorrent (zero secrets) to map library items to
// torrents by inode and flag orphan torrents, suspected copies, and Soulseek
// leftovers.

import { existsSync, readFileSync, renameSync, writeFileSync } from "node:fs";

import { runCli } from "../ts-lib/cli.ts";
import { isRecord } from "../ts-lib/guards.ts";
import { mediaBrowserAuthHeader } from "../ts-lib/http.ts";
import { classifyMediaGraph, type MediaAuditReport } from "./media-graph.ts";
import {
  collectSnapshot,
  formatBytes,
  loadMediaCliConfig,
} from "./media-io.ts";
import { readSeerrApiKey } from "./media-rm.ts";

const printReport = (report: MediaAuditReport): void => {
  console.log(`Total unique bytes: ${formatBytes(report.totalUniqueBytes)}`);
  console.log(
    `Downloads complete: ${String(report.downloadsCompleteFiles)} files (${formatBytes(report.downloadsCompleteBytes)})`,
  );
  console.log("");
  console.log("Libraries:");

  for (const library of report.libraries) {
    console.log(
      `  ${library.name} (${library.path}): ${formatBytes(library.totalBytes)} | linked=${formatBytes(library.linkedBytes)} (${String(library.linkedFiles)}) | library-only=${formatBytes(library.libraryOnlyBytes)} (${String(library.libraryOnlyFiles)}) | copies=${String(library.suspectedCopies.length)}`,
    );

    for (const copy of library.suspectedCopies) {
      console.log(
        `    COPY (${formatBytes(copy.size)}): ${copy.libraryPath} <-> ${copy.downloadPath}`,
      );
    }

    for (const entry of library.entries) {
      const tag =
        entry.torrentHashes.length > 0
          ? `torrents=${entry.torrentHashes.map((hash) => hash.slice(0, 8)).join(",")}`
          : "library-only";

      console.log(`    - ${entry.path} (${formatBytes(entry.bytes)}, ${tag})`);
    }
  }

  console.log("");
  console.log(`Orphan torrents (${String(report.orphanTorrents.length)}):`);

  for (const torrent of report.orphanTorrents) {
    console.log(
      `  ${torrent.hash.slice(0, 10)}  ${formatBytes(torrent.size)}  [${torrent.category || "none"}]  ${torrent.name}`,
    );
  }

  if (report.untrackedDownloads.length > 0) {
    console.log("");
    console.log(
      `Untracked files in downloads/complete: ${String(report.untrackedDownloads.length)} (${formatBytes(report.untrackedDownloadBytes)})`,
    );
  }

  if (report.soulseek.totalFiles <= 0) {
    return;
  }

  console.log("");
  console.log(
    `Soulseek downloads: ${formatBytes(report.soulseek.totalBytes)} (failed_imports=${formatBytes(report.soulseek.failedImportsBytes)})`,
  );

  for (const item of report.soulseek.leftovers) {
    console.log(
      `  - ${item.name} (${formatBytes(item.bytes)}, ${String(item.files)} files)`,
    );
  }
};

type Row = Record<string, unknown>;

export const subtitleCounts = (items: Row[]) => {
  let english = 0,
    portuguese = 0,
    unknown = 0;

  for (const item of items) {
    const streams = item["MediaStreams"];

    if (!Array.isArray(streams) || !streams.every(isRecord)) {
      unknown++;
      continue;
    }

    const languages = streams
      .filter((s) => s["Type"] === "Subtitle")
      .map((s) => String(s["Language"]).toLowerCase());

    if (languages.some((l) => ["en", "eng"].includes(l))) english++;

    if (languages.some((l) => ["pob", "por", "pt", "pt-br"].includes(l))) {
      portuguese++;
    }
  }

  return { eligible: items.length, english, portuguese, unknown };
};

const readCatalogPage = async (response: Response, isJellyfin: boolean) => {
  if (!response.ok) throw new Error("catalog HTTP " + String(response.status));
  const data: unknown = await response.json();
  if (!isRecord(data)) throw new Error("invalid catalog");
  const batch: unknown = data[isJellyfin ? "Items" : "results"];
  const info = isJellyfin ? data : data["pageInfo"];
  const totalKey = isJellyfin ? "TotalRecordCount" : "results";
  const total = isRecord(info) ? info[totalKey] : undefined;

  if (
    typeof total !== "number" ||
    !Array.isArray(batch) ||
    !batch.every(isRecord)
  ) {
    throw new Error("incomplete catalog");
  }

  return { batch, total };
};

const pages = async (
  url: string,
  headers: Record<string, string>,
  isJellyfin: boolean,
) => {
  const rows: Row[] = [];
  const seen = new Set<unknown>();

  while (rows.length < 1_000_000) {
    const query = isJellyfin ? "&limit=200&startIndex=" : "?take=100&skip=";

    const response = await fetch(url + query + String(rows.length), {
      headers,
      redirect: "error",
      signal: AbortSignal.timeout(30_000),
    });

    const { batch, total } = await readCatalogPage(response, isJellyfin);

    for (const item of batch) {
      const id = item[isJellyfin ? "Id" : "id"];
      if (!id || seen.has(id)) throw new Error("ambiguous catalog page");
      seen.add(id);
      rows.push(item);
    }

    if (rows.length === total) return rows;

    if (batch.length === 0 || rows.length > total) {
      throw new Error("catalog changed");
    }
  }

  throw new Error("catalog pagination limit");
};

export const requestStats = (
  requests: Row[],
  items: Row[],
  prior: Row,
  now: number,
) => {
  const available = new Set<string>();

  for (const item of items) {
    const ids = item["ProviderIds"];
    if (!isRecord(ids) || !ids["Tmdb"]) continue;
    const type = item["Type"] === "Series" ? "tv" : "movie";
    available.add(type + ":" + String(ids["Tmdb"]));
  }

  const first: Record<string, number> = {};
  const since = typeof prior["since"] === "number" ? prior["since"] : now;
  const previous = isRecord(prior["first"]) ? prior["first"] : {};

  let excluded = 0,
    pending = 0,
    seconds = 0;

  for (const request of requests) {
    const media = request["media"];
    const created = Date.parse(String(request["createdAt"]));

    if (
      !isRecord(media) ||
      request["status"] !== 2 ||
      request["is4k"] === true ||
      !Number.isFinite(created) ||
      created > now ||
      created < since ||
      !["movie", "tv"].includes(String(media["mediaType"])) ||
      !media["tmdbId"]
    ) {
      excluded++;
      continue;
    }

    const key = String(request["id"]) + "-" + String(created);
    const old = previous[key];

    if (typeof old === "number") {
      first[key] = old;
    } else if (
      media["status"] === 5 &&
      available.has(String(media["mediaType"]) + ":" + String(media["tmdbId"]))
    ) {
      first[key] = now;
    } else {
      pending++;
      continue;
    }

    seconds += (first[key] - created) / 1000;
  }

  return { excluded, first, pending, seconds, since };
};

const catalog = async (configPath: string, port: string) => {
  const config = loadMediaCliConfig(configPath);
  const directory = process.env["STATE_DIRECTORY"];

  if (!directory || !config.seerr || !/^\d+$/.test(port)) {
    throw new Error("missing catalog settings");
  }

  const credential = process.env["CREDENTIALS_DIRECTORY"];
  const key = await readSeerrApiKey(credential + "/seerr");
  if (!key) throw new Error("no Seerr credential");

  const items = await pages(
    "http://127.0.0.1:" +
      port +
      "/Items?recursive=true&includeItemTypes=Movie,Episode,Series&fields=MediaStreams,ProviderIds",
    {
      Authorization: mediaBrowserAuthHeader(
        "arr-catalog",
        "arr-catalog",
        readFileSync(credential + "/jellyfin", "utf8").trim(),
      ),
    },
    true,
  );

  const requests = await pages(
    config.seerr.url + "/api/v1/request",
    { "X-Api-Key": key },
    false,
  );

  const path = directory + "/first.json";

  const prior: unknown = existsSync(path)
    ? JSON.parse(readFileSync(path, "utf8"))
    : {};

  if (!isRecord(prior)) throw new Error("invalid first-seen state");

  const r = requestStats(
    requests,
    items.filter(
      (index) => index["Type"] === "Movie" || index["Type"] === "Series",
    ),
    prior,
    Date.now(),
  );

  writeFileSync(
    path + ".new",
    JSON.stringify({ first: r.first, since: r.since }),
    { mode: 0o600 },
  );
  renameSync(path + ".new", path);
  console.log(`arr_requests_observed ${String(Object.keys(r.first).length)}`);
  console.log(`arr_requests_pending ${String(r.pending)}`);
  console.log(`arr_requests_excluded ${String(r.excluded)}`);
  console.log(`arr_requests_observed_seconds_sum ${String(r.seconds)}`);

  const counted = items.filter(
    (index) => index["Type"] === "Movie" || index["Type"] === "Episode",
  );

  const subtitles = Object.entries(subtitleCounts(counted));

  for (const [kind, value] of subtitles) {
    console.log(`arr_subtitle_items{kind="${kind}"} ${value}`);
  }
};

export const main = async (): Promise<void> => {
  const [configPath, ...rest] = process.argv.slice(2);

  if (configPath === undefined) {
    console.error("usage: media-audit <config.json> [--json]");
    process.exitCode = 2;
    return;
  }

  if (rest[0] === "--catalog" && rest[1]) return catalog(configPath, rest[1]);

  if (rest.length === 1 && rest[0] === "--metrics") {
    const report = classifyMediaGraph(
      await collectSnapshot(loadMediaCliConfig(configPath)),
    );

    const copies = report.libraries.flatMap((l) => l.suspectedCopies);
    console.log(`arr_media_logical_bytes ${String(report.totalUniqueBytes)}`);
    console.log(
      `arr_media_untracked_bytes ${String(report.untrackedDownloadBytes)}`,
    );
    console.log(
      `arr_media_suspected_copy_bytes ${String(copies.reduce((n, f) => n + f.size, 0))}`,
    );
    console.log(
      `arr_media_orphan_candidates ${String(report.orphanTorrents.length)}`,
    );
    console.log(
      `arr_media_unknown_torrents ${String(report.torrents.filter((t) => t.status === "unknown").length)}`,
    );
    return;
  }

  let isJsonOutput = false;

  for (const flag of rest) {
    if (flag === "--json") {
      isJsonOutput = true;
    } else if (flag === "--help" || flag === "-h") {
      console.log("usage: media-audit [--json]");
      return;
    } else {
      console.error(`unknown option: ${flag}`);
      process.exitCode = 2;
      return;
    }
  }

  const config = loadMediaCliConfig(configPath);
  const snapshot = await collectSnapshot(config);
  const report = classifyMediaGraph(snapshot);

  if (isJsonOutput) {
    console.log(JSON.stringify(report, null, 2));
  } else {
    printReport(report);
  }
};

if (import.meta.main) {
  await runCli("media-audit", main);
}
