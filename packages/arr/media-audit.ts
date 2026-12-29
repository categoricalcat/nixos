// Read-only media hardlink and torrent auditor: scans /persist/media via lstat
// and queries loopback qBittorrent (zero secrets) to map library items to
// torrents by inode and flag orphan torrents, suspected copies, and Soulseek
// leftovers.

import { classifyMediaGraph, type MediaAuditReport } from "./media-graph.ts";
import {
  collectSnapshot,
  formatBytes,
  loadMediaCliConfig,
} from "./media-io.ts";
import { fromAsync } from "./outcome.ts";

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

export const main = async (): Promise<void> => {
  const [configPath, ...rest] = process.argv.slice(2);

  if (configPath === undefined) {
    console.error("usage: media-audit <config.json> [--json]");
    process.exitCode = 2;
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
  const outcome = await fromAsync(main);

  if (!outcome.ok) {
    console.error(
      `media-audit: ${outcome.error instanceof Error ? outcome.error.message : String(outcome.error)}`,
    );
    process.exitCode = 1;
  }
}
