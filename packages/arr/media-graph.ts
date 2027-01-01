// Pure hardlink graph analyzer and safe media removal planner.
//
// Operates exclusively on in-memory filesystem + torrent snapshots so every
// safety invariant (strict root containment, zero-collateral torrent selection,
// shared-torrent protection, orphan guard, deduplicated reclaimed-byte math,
// and copy-vs-hardlink classification) is deterministic and property-tested.

import path from "node:path";

export interface FileEntry {
  dev: number;
  ino: number;
  nlink: number;
  path: string;
  size: number;
}

export interface KeptSharedTorrent {
  keptLibraryPaths: string[];
  torrent: TorrentInfo;
}

export interface LibraryAudit {
  entries: LibraryEntrySummary[];
  libraryOnlyBytes: number;
  libraryOnlyFiles: number;
  linkedBytes: number;
  linkedFiles: number;
  name: string;
  path: string;
  suspectedCopies: SuspectedCopy[];
  totalBytes: number;
  totalFiles: number;
}

export interface LibraryEntrySummary {
  bytes: number;
  path: string;
  torrentHashes: string[];
}

export interface LibraryRoot {
  app?: string;
  name: string;
  path: string;
}

export interface MediaAuditReport {
  downloadsCompleteBytes: number;
  downloadsCompleteFiles: number;
  libraries: LibraryAudit[];
  orphanTorrents: TorrentInfo[];
  soulseek: SoulseekAudit;
  torrents: TorrentAudit[];
  totalUniqueBytes: number;
  untrackedDownloadBytes: number;
  untrackedDownloads: FileEntry[];
}

export interface MediaSnapshot {
  downloadsCompleteDir: string;
  downloadsSoulseekDir: string;
  files: readonly FileEntry[];
  libraries: readonly LibraryRoot[];
  torrents: readonly TorrentInfo[];
}

export interface OrphanRemovalPlan {
  reclaimedBytes: number;
  torrent: TorrentInfo;
}

export interface PathRemovalPlan {
  app: string;
  deleteTorrents: TorrentInfo[];
  keptSharedTorrents: KeptSharedTorrent[];
  library: LibraryRoot;
  reclaimedBytes: number;
  targetFileCount: number;
  targetPath: string;
}

export type PlanResult<T> =
  { error: string; ok: false } | { ok: true; plan: T };

export interface SoulseekAudit {
  failedImportsBytes: number;
  failedImportsFiles: number;
  leftovers: { bytes: number; files: number; name: string }[];
  totalBytes: number;
  totalFiles: number;
}

export interface SuspectedCopy {
  downloadPath: string;
  libraryPath: string;
  size: number;
}

export interface TorrentAudit {
  libraryEntries: string[];
  status: "linked" | "orphan" | "unknown";
  torrent: TorrentInfo;
}

export interface TorrentInfo {
  amountLeft: number;
  category: string;
  contentPath: string;
  hash: string;
  name: string;
  ratio: number;
  size: number;
  state: string;
}

const COPY_MIN_BYTES = 1_048_576;

export const inodeKey = (development: number, ino: number): string =>
  `${String(development)}:${String(ino)}`;

export const normalizePosixPath = (rawPath: string): string => {
  const normalized = path.posix.normalize(rawPath);

  return normalized.length > 1 && normalized.endsWith("/")
    ? normalized.slice(0, -1)
    : normalized;
};

export const isPathAtOrInside = (candidate: string, root: string): boolean =>
  candidate === root || candidate.startsWith(`${root}/`);

export const isStrictlyInside = (candidate: string, root: string): boolean =>
  candidate !== root && candidate.startsWith(`${root}/`);

const hasUnsafeSegments = (rawPath: string): boolean => {
  return rawPath.startsWith("/") ? rawPath.split("/").includes("..") : true;
};

const topEntryUnder = (filePath: string, rootPath: string): string => {
  const relative = filePath.slice(rootPath.length + 1);
  const slash = relative.indexOf("/");
  const segment = slash === -1 ? relative : relative.slice(0, slash);
  return `${rootPath}/${segment}`;
};

const filesOfTorrent = (
  torrent: TorrentInfo,
  completeFiles: readonly FileEntry[],
): FileEntry[] => {
  const contentPath = normalizePosixPath(torrent.contentPath);
  return completeFiles.filter((file) =>
    isPathAtOrInside(file.path, contentPath),
  );
};

const completedFiles = (s: MediaSnapshot) =>
  s.files.filter((f) => isStrictlyInside(f.path, s.downloadsCompleteDir));

const stableStates = new Set([
  "forcedUP",
  "pausedUP",
  "queuedUP",
  "stalledUP",
  "stoppedUP",
  "uploading",
]);

const verifiedContent = (
  s: MediaSnapshot,
  t: TorrentInfo,
  files: readonly FileEntry[],
) =>
  stableStates.has(t.state) &&
  t.amountLeft === 0 &&
  t.size > 0 &&
  isStrictlyInside(t.contentPath, s.downloadsCompleteDir) &&
  files.length > 0 &&
  files.reduce((n, f) => n + f.size, 0) === t.size &&
  s.torrents.every(
    (other) =>
      other === t ||
      !(
        other.hash === t.hash ||
        isPathAtOrInside(other.contentPath, t.contentPath) ||
        isPathAtOrInside(t.contentPath, other.contentPath)
      ),
  );

const isVerifiedOrphan = (
  snapshot: MediaSnapshot,
  torrent: TorrentInfo,
  matched: readonly FileEntry[],
) =>
  matched.every((file) => file.nlink === 1) &&
  verifiedContent(snapshot, torrent, matched);

const uniqueInodeBytes = (files: readonly FileEntry[]): number => {
  const seen = new Map<string, number>();

  for (const file of files) {
    seen.set(inodeKey(file.dev, file.ino), file.size);
  }

  let total = 0;

  for (const size of seen.values()) total += size;

  return total;
};

const normalizeSnapshot = (snapshot: MediaSnapshot): MediaSnapshot => ({
  downloadsCompleteDir: normalizePosixPath(snapshot.downloadsCompleteDir),
  downloadsSoulseekDir: normalizePosixPath(snapshot.downloadsSoulseekDir),
  files: snapshot.files.map((file) => ({
    ...file,
    path: normalizePosixPath(file.path),
  })),
  libraries: snapshot.libraries.map((library) => ({
    ...library,
    path: normalizePosixPath(library.path),
  })),
  torrents: snapshot.torrents.map((torrent) => ({
    ...torrent,
    contentPath: normalizePosixPath(torrent.contentPath),
  })),
});

const indexCompleteDownloads = (completeFiles: readonly FileEntry[]) => {
  const completeInodes = new Set<string>();
  const completeBySize = new Map<number, FileEntry[]>();

  for (const file of completeFiles) {
    completeInodes.add(inodeKey(file.dev, file.ino));
    if (file.size < COPY_MIN_BYTES) continue;
    const bucket = completeBySize.get(file.size) ?? [];
    bucket.push(file);
    completeBySize.set(file.size, bucket);
  }

  return { completeBySize, completeInodes };
};

const indexTorrents = (
  torrents: readonly TorrentInfo[],
  completeFiles: readonly FileEntry[],
) => {
  const torrentByInode = new Map<string, Set<string>>();
  const trackedDownloadPaths = new Set<string>();
  const torrentFileMap = new Map<string, FileEntry[]>();

  for (const torrent of torrents) {
    const matched = filesOfTorrent(torrent, completeFiles);
    torrentFileMap.set(torrent.hash, matched);

    for (const file of matched) {
      trackedDownloadPaths.add(file.path);
      const key = inodeKey(file.dev, file.ino);
      const hashes = torrentByInode.get(key) ?? new Set<string>();
      hashes.add(torrent.hash);
      torrentByInode.set(key, hashes);
    }
  }

  return { torrentByInode, torrentFileMap, trackedDownloadPaths };
};

const findSuspectedCopy = (
  file: FileEntry,
  key: string,
  completeBySize: ReadonlyMap<number, readonly FileEntry[]>,
): SuspectedCopy | undefined => {
  if (file.nlink !== 1 || file.size < COPY_MIN_BYTES) return undefined;

  const sameSize = (completeBySize.get(file.size) ?? []).find(
    (candidate) => inodeKey(candidate.dev, candidate.ino) !== key,
  );

  if (sameSize === undefined) return undefined;
  return {
    downloadPath: sameSize.path,
    libraryPath: file.path,
    size: file.size,
  };
};

const collectEntryHashes = (
  files: readonly FileEntry[],
  torrentByInode: ReadonlyMap<string, ReadonlySet<string>>,
): string[] => {
  const hashes = new Set<string>();

  for (const file of files) {
    const matched = torrentByInode.get(inodeKey(file.dev, file.ino));
    if (matched === undefined) continue;
    for (const hash of matched) hashes.add(hash);
  }

  return [...hashes].toSorted((a, b) => a.localeCompare(b));
};

const auditLibrary = (
  library: LibraryRoot,
  files: readonly FileEntry[],
  completeInodes: ReadonlySet<string>,
  completeBySize: ReadonlyMap<number, readonly FileEntry[]>,
  torrentByInode: ReadonlyMap<string, ReadonlySet<string>>,
  libraryEntryByInode: Map<string, Set<string>>,
): LibraryAudit => {
  const libraryFiles = files.filter((file) =>
    isStrictlyInside(file.path, library.path),
  );

  const entryFiles = new Map<string, FileEntry[]>();
  const suspectedCopies: SuspectedCopy[] = [];
  let linkedBytes = 0;
  let linkedFiles = 0;
  let libraryOnlyBytes = 0;
  let libraryOnlyFiles = 0;

  for (const file of libraryFiles) {
    const key = inodeKey(file.dev, file.ino);
    const topPath = topEntryUnder(file.path, library.path);
    const entrySet = libraryEntryByInode.get(key) ?? new Set<string>();
    entrySet.add(topPath);
    libraryEntryByInode.set(key, entrySet);

    const bucket = entryFiles.get(topPath) ?? [];
    bucket.push(file);
    entryFiles.set(topPath, bucket);

    if (completeInodes.has(key)) {
      linkedBytes += file.size;
      linkedFiles += 1;
      continue;
    }

    libraryOnlyBytes += file.size;
    libraryOnlyFiles += 1;
    const copy = findSuspectedCopy(file, key, completeBySize);
    if (copy !== undefined) suspectedCopies.push(copy);
  }

  const entries: LibraryEntrySummary[] = [...entryFiles]
    .map(([entryPath, group]) => ({
      bytes: uniqueInodeBytes(group),
      path: entryPath,
      torrentHashes: collectEntryHashes(group, torrentByInode),
    }))
    .toSorted((a, b) => a.path.localeCompare(b.path));

  return {
    entries,
    libraryOnlyBytes,
    libraryOnlyFiles,
    linkedBytes,
    linkedFiles,
    name: library.name,
    path: library.path,
    suspectedCopies: suspectedCopies.toSorted((a, b) =>
      a.libraryPath.localeCompare(b.libraryPath),
    ),
    totalBytes: linkedBytes + libraryOnlyBytes,
    totalFiles: libraryFiles.length,
  };
};

const torrentStatus = (
  entries: readonly string[],
  snapshot: MediaSnapshot,
  torrent: TorrentInfo,
  matched: readonly FileEntry[],
): TorrentAudit["status"] => {
  if (entries.length > 0) return "linked";
  return isVerifiedOrphan(snapshot, torrent, matched) ? "orphan" : "unknown";
};

const auditTorrents = (
  snapshot: MediaSnapshot,
  torrentFileMap: ReadonlyMap<string, readonly FileEntry[]>,
  libraryEntryByInode: ReadonlyMap<string, ReadonlySet<string>>,
) => {
  const audited: TorrentAudit[] = [];
  const orphanTorrents: TorrentInfo[] = [];

  for (const torrent of snapshot.torrents) {
    const matched = torrentFileMap.get(torrent.hash) ?? [];
    const linkedEntries = new Set<string>();

    for (const file of matched) {
      const entries = libraryEntryByInode.get(inodeKey(file.dev, file.ino));
      if (entries === undefined) continue;
      for (const entryPath of entries) linkedEntries.add(entryPath);
    }

    const sortedEntries = [...linkedEntries].toSorted((a, b) =>
      a.localeCompare(b),
    );

    const status = torrentStatus(sortedEntries, snapshot, torrent, matched);

    audited.push({ libraryEntries: sortedEntries, status, torrent });
    if (status === "orphan") orphanTorrents.push(torrent);
  }

  return { audited, orphanTorrents };
};

const auditSoulseek = (
  soulseekFiles: readonly FileEntry[],
  soulseekDirectory: string,
): SoulseekAudit => {
  const failedDirectory = `${soulseekDirectory}/failed_imports`;
  let failedImportsBytes = 0;
  let failedImportsFiles = 0;
  const leftoverGroups = new Map<string, { bytes: number; files: number }>();

  for (const file of soulseekFiles) {
    if (isStrictlyInside(file.path, failedDirectory)) {
      failedImportsBytes += file.size;
      failedImportsFiles += 1;
      continue;
    }

    const topName = topEntryUnder(file.path, soulseekDirectory).slice(
      soulseekDirectory.length + 1,
    );

    const current = leftoverGroups.get(topName) ?? { bytes: 0, files: 0 };
    current.bytes += file.size;
    current.files += 1;
    leftoverGroups.set(topName, current);
  }

  const leftovers = [...leftoverGroups]
    .map(([name, stats]) => ({ ...stats, name }))
    .toSorted((a, b) => b.bytes - a.bytes || a.name.localeCompare(b.name));

  return {
    failedImportsBytes,
    failedImportsFiles,
    leftovers,
    totalBytes: uniqueInodeBytes(soulseekFiles),
    totalFiles: soulseekFiles.length,
  };
};

export const classifyMediaGraph = (raw: MediaSnapshot): MediaAuditReport => {
  const snapshot = normalizeSnapshot(raw);

  const completeFiles = completedFiles(snapshot);

  const soulseekFiles = snapshot.files.filter((file) =>
    isStrictlyInside(file.path, snapshot.downloadsSoulseekDir),
  );

  const { completeBySize, completeInodes } =
    indexCompleteDownloads(completeFiles);

  const { torrentByInode, torrentFileMap, trackedDownloadPaths } =
    indexTorrents(snapshot.torrents, completeFiles);

  const libraryEntryByInode = new Map<string, Set<string>>();

  const libraries = snapshot.libraries.map((library) =>
    auditLibrary(
      library,
      snapshot.files,
      completeInodes,
      completeBySize,
      torrentByInode,
      libraryEntryByInode,
    ),
  );

  const { audited, orphanTorrents } = auditTorrents(
    snapshot,
    torrentFileMap,
    libraryEntryByInode,
  );

  const untrackedDownloads = completeFiles
    .filter((file) => !trackedDownloadPaths.has(file.path))
    .toSorted((a, b) => a.path.localeCompare(b.path));

  return {
    downloadsCompleteBytes: uniqueInodeBytes(completeFiles),
    downloadsCompleteFiles: completeFiles.length,
    libraries,
    orphanTorrents: orphanTorrents.toSorted(
      (a, b) => b.size - a.size || a.hash.localeCompare(b.hash),
    ),
    soulseek: auditSoulseek(soulseekFiles, snapshot.downloadsSoulseekDir),
    torrents: audited.toSorted(
      (a, b) =>
        b.torrent.size - a.torrent.size ||
        a.torrent.hash.localeCompare(b.torrent.hash),
    ),
    totalUniqueBytes: uniqueInodeBytes(snapshot.files),
    untrackedDownloadBytes: uniqueInodeBytes(untrackedDownloads),
    untrackedDownloads,
  };
};

const indexKeptLibraryPaths = (
  keptFiles: readonly FileEntry[],
): Map<string, Set<string>> => {
  const byInode = new Map<string, Set<string>>();

  for (const file of keptFiles) {
    const key = inodeKey(file.dev, file.ino);
    const paths = byInode.get(key) ?? new Set<string>();
    paths.add(file.path);
    byInode.set(key, paths);
  }

  return byInode;
};

const classifyTorrentForTarget = (
  matchedFiles: readonly FileEntry[],
  targetInodes: ReadonlyMap<string, number>,
  keptLibraryByInode: ReadonlyMap<string, ReadonlySet<string>>,
) => {
  let isTouchesTarget = false;
  const keptPaths = new Set<string>();

  for (const file of matchedFiles) {
    const key = inodeKey(file.dev, file.ino);
    if (targetInodes.has(key)) isTouchesTarget = true;
    const kept = keptLibraryByInode.get(key);
    if (kept === undefined) continue;

    for (const keptPath of kept) keptPaths.add(keptPath);
  }

  return { keptPaths, touchesTarget: isTouchesTarget };
};

const countRemovedInodeLinks = (
  files: readonly FileEntry[],
  removedPaths: ReadonlySet<string>,
): Map<string, number> => {
  const counts = new Map<string, number>();

  for (const file of files) {
    if (!removedPaths.has(file.path)) continue;
    const key = inodeKey(file.dev, file.ino);
    counts.set(key, (counts.get(key) ?? 0) + 1);
  }

  return counts;
};

const computeReclaimedBytes = (
  allFiles: readonly FileEntry[],
  removedPaths: ReadonlySet<string>,
  removedCandidates: ReadonlyMap<string, number>,
): number => {
  const survivingInodes = new Set<string>();
  const removedLinks = countRemovedInodeLinks(allFiles, removedPaths);

  for (const file of allFiles) {
    const key = inodeKey(file.dev, file.ino);

    if (!removedPaths.has(file.path) || removedLinks.get(key) !== file.nlink) {
      survivingInodes.add(key);
    }
  }

  let reclaimedBytes = 0;

  for (const [key, size] of removedCandidates) {
    if (!survivingInodes.has(key)) reclaimedBytes += size;
  }

  return reclaimedBytes;
};

const hasUnaccountedLink = (
  files: readonly FileEntry[],
  completeFiles: readonly FileEntry[],
  removedPaths: ReadonlySet<string>,
) => {
  const counts = countRemovedInodeLinks(files, removedPaths);

  return completeFiles.some(
    (file) =>
      removedPaths.has(file.path) &&
      counts.get(inodeKey(file.dev, file.ino)) !== file.nlink,
  );
};

export const planPathRemoval = (
  raw: MediaSnapshot,
  rawTargetPath: string,
  shouldKeepTorrents = false,
): PlanResult<PathRemovalPlan> => {
  if (rawTargetPath.trim() === "" || hasUnsafeSegments(rawTargetPath)) {
    return {
      error: `refusing unsafe or relative target path: ${rawTargetPath}`,
      ok: false,
    };
  }

  const snapshot = normalizeSnapshot(raw);
  const targetPath = normalizePosixPath(rawTargetPath);

  const library = snapshot.libraries.find(
    (candidate) =>
      candidate.app !== undefined &&
      isStrictlyInside(targetPath, candidate.path),
  );

  if (library === undefined || library.app === undefined) {
    return {
      error: `target must be strictly inside a managed library root: ${targetPath}`,
      ok: false,
    };
  }

  const allLibraryFiles = snapshot.files.filter((file) =>
    snapshot.libraries.some((root) => isStrictlyInside(file.path, root.path)),
  );

  const targetFiles = allLibraryFiles.filter((file) =>
    isPathAtOrInside(file.path, targetPath),
  );

  const keptLibraryByInode = indexKeptLibraryPaths(
    allLibraryFiles.filter((file) => !isPathAtOrInside(file.path, targetPath)),
  );

  const completeFiles = completedFiles(snapshot);

  const targetInodes = new Map(
    targetFiles.map((file) => [inodeKey(file.dev, file.ino), file.size]),
  );

  const deleteTorrents: TorrentInfo[] = [];
  const keptSharedTorrents: KeptSharedTorrent[] = [];
  const removedPaths = new Set(targetFiles.map((file) => file.path));
  const removedCandidates = new Map<string, number>(targetInodes);

  for (const torrent of snapshot.torrents) {
    const matched = filesOfTorrent(torrent, completeFiles);

    const { keptPaths, touchesTarget } = classifyTorrentForTarget(
      matched,
      targetInodes,
      keptLibraryByInode,
    );

    if (!touchesTarget || shouldKeepTorrents) continue;

    if (keptPaths.size > 0) {
      keptSharedTorrents.push({
        keptLibraryPaths: [...keptPaths].toSorted((a, b) => a.localeCompare(b)),
        torrent,
      });
      continue;
    }

    if (!verifiedContent(snapshot, torrent, matched)) {
      return { error: "cannot verify complete torrent ownership", ok: false };
    }

    deleteTorrents.push(torrent);

    for (const file of matched) {
      removedPaths.add(file.path);
      removedCandidates.set(inodeKey(file.dev, file.ino), file.size);
    }
  }

  if (
    deleteTorrents.length > 0 &&
    hasUnaccountedLink(snapshot.files, completeFiles, removedPaths)
  ) {
    return { error: "unaccounted hardlink", ok: false };
  }

  return {
    ok: true,
    plan: {
      app: library.app,
      deleteTorrents: deleteTorrents.toSorted((a, b) =>
        a.hash.localeCompare(b.hash),
      ),
      keptSharedTorrents: keptSharedTorrents.toSorted((a, b) =>
        a.torrent.hash.localeCompare(b.torrent.hash),
      ),
      library,
      reclaimedBytes: computeReclaimedBytes(
        snapshot.files,
        removedPaths,
        removedCandidates,
      ),
      targetFileCount: targetFiles.length,
      targetPath,
    },
  };
};

const selectUniqueTorrent = (
  torrents: readonly TorrentInfo[],
  selector: string,
): { error: string; ok: false } | { ok: true; torrent: TorrentInfo } => {
  const cleaned = selector.trim();
  if (cleaned === "") return { error: "empty torrent selector", ok: false };
  const lowered = cleaned.toLowerCase();

  const matches = torrents.filter(
    (torrent) =>
      torrent.hash.toLowerCase() === lowered ||
      (lowered.length >= 6 && torrent.hash.toLowerCase().startsWith(lowered)) ||
      torrent.name === cleaned,
  );

  if (matches.length === 0) {
    return { error: `no torrent matches "${cleaned}"`, ok: false };
  }

  if (matches.length > 1 || matches[0] === undefined) {
    return {
      error: `ambiguous torrent selector "${cleaned}" matched ${String(matches.length)} torrents`,
      ok: false,
    };
  }

  return { ok: true, torrent: matches[0] };
};

export const planOrphanTorrentRemoval = (
  raw: MediaSnapshot,
  selector: string,
): PlanResult<OrphanRemovalPlan> => {
  const snapshot = normalizeSnapshot(raw);
  const selected = selectUniqueTorrent(snapshot.torrents, selector);
  if (!selected.ok) return selected;
  const { torrent } = selected;

  const completeFiles = completedFiles(snapshot);

  const matchedFiles = filesOfTorrent(torrent, completeFiles);

  if (!isVerifiedOrphan(snapshot, torrent, matchedFiles)) {
    return {
      error: "refusing to delete non-orphan or unverified torrent",
      ok: false,
    };
  }

  const matchedPaths = new Set(matchedFiles.map((file) => file.path));

  const matchedInodes = new Map(
    matchedFiles.map((file) => [inodeKey(file.dev, file.ino), file.size]),
  );

  const linkedLibraryPaths = snapshot.files
    .filter(
      (file) =>
        matchedInodes.has(inodeKey(file.dev, file.ino)) &&
        snapshot.libraries.some((root) =>
          isStrictlyInside(file.path, root.path),
        ),
    )
    .map((file) => file.path);

  if (linkedLibraryPaths.length > 0) {
    return {
      error: `refusing to delete non-orphan torrent "${torrent.name}"; still hardlinked to: ${linkedLibraryPaths.slice(0, 5).join(", ")}`,
      ok: false,
    };
  }

  return {
    ok: true,
    plan: {
      reclaimedBytes: computeReclaimedBytes(
        snapshot.files,
        matchedPaths,
        matchedInodes,
      ),
      torrent,
    },
  };
};
