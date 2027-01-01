// Unit and seeded property tests for packages/arr/media-graph.ts.
//
// Evidence label: type-checked (tsc --noEmit) and example + seeded-property
// tested (node --test, mulberry32) over generated hardlink graphs covering
// single-file, multi-file, shared season-pack, orphan, copy, and traversal
// inputs. Not formally verified.

import assert from "node:assert/strict";
import { test } from "node:test";

import {
  classifyMediaGraph,
  type FileEntry,
  inodeKey,
  type LibraryRoot,
  type MediaSnapshot,
  planOrphanTorrentRemoval,
  planPathRemoval,
  type TorrentInfo,
} from "./media-graph.ts";

const LIBRARIES: readonly LibraryRoot[] = [
  { app: "radarr", name: "movies", path: "/persist/media/movies" },
  { app: "sonarr", name: "tv", path: "/persist/media/tv" },
  { app: "lidarr", name: "music", path: "/persist/media/music" },
  { app: "readarr", name: "books", path: "/persist/media/books" },
  { name: "podcasts", path: "/persist/media/podcasts" },
];

const DOWNLOADS_COMPLETE = "/persist/media/downloads/complete";
const DOWNLOADS_SOULSEEK = "/persist/media/downloads/soulseek";

const mulberry32 = (seed: number) => {
  let state = seed;

  return () => {
    state = Math.trunc(state + 0x6d_2b_79_f5);
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4_294_967_296;
  };
};

const makeTorrent = (
  hash: string,
  name: string,
  contentPath: string,
  size: number,
  category = "radarr",
): TorrentInfo => ({
  amountLeft: 0,
  category,
  contentPath,
  hash,
  name,
  ratio: 2.5,
  size,
  state: "stalledUP",
});

const countByInode = (files: readonly FileEntry[]) => {
  const counts = new Map<string, number>();

  for (const file of files) {
    const key = inodeKey(file.dev, file.ino);
    counts.set(key, (counts.get(key) ?? 0) + 1);
  }

  return counts;
};

const appendTorrentFiles = (
  trial: number,
  tIndex: number,
  itemCount: number,
  itemPaths: readonly string[],
  nextIno: { value: number },
  files: FileEntry[],
  random: () => number,
) => {
  const hash = `h${String(trial).padStart(4, "0")}${String(tIndex).padStart(4, "0")}`;
  const directory = `${DOWNLOADS_COMPLETE}/T_${String(tIndex)}`;
  const fileCount = 1 + Math.floor(random() * 4);
  const inoSet = new Set<string>();
  let totalSize = 0;

  for (let fIndex = 0; fIndex < fileCount; fIndex += 1) {
    const ino = nextIno.value;
    nextIno.value += 1;
    const size = 1_000_000 + Math.floor(random() * 9_000_000);
    totalSize += size;
    const linkedItems: number[] = [];

    for (let indexIndex = 0; indexIndex < itemCount; indexIndex += 1) {
      if (random() < 0.28) linkedItems.push(indexIndex);
    }

    const nlink = 1 + linkedItems.length;
    files.push({
      dev: 1,
      ino,
      nlink,
      path: `${directory}/f${String(fIndex)}.mkv`,
      size,
    });
    inoSet.add(inodeKey(1, ino));

    for (const indexIndex of linkedItems) {
      files.push({
        dev: 1,
        ino,
        nlink,
        path: `${itemPaths[indexIndex] ?? ""}/t${String(tIndex)}_f${String(fIndex)}.mkv`,
        size,
      });
    }
  }

  return {
    hash,
    inoSet,
    torrent: makeTorrent(
      hash,
      `Torrent_${String(tIndex)}`,
      directory,
      totalSize,
    ),
  };
};

const generateTrialSnapshot = (trial: number, random: () => number) => {
  const files: FileEntry[] = [];
  const torrents: TorrentInfo[] = [];
  const nextIno = { value: 1 };
  const itemCount = 2 + Math.floor(random() * 5);
  const torrentCount = trial % 25 === 0 ? 0 : 1 + Math.floor(random() * 5);

  const managedLibraries = LIBRARIES.filter(
    (library) => library.app !== undefined,
  );

  const itemPaths = Array.from({ length: itemCount }, (_, index) => {
    const library =
      managedLibraries[Math.floor(random() * managedLibraries.length)] ??
      LIBRARIES[0]!;

    return `${library.path}/Item_${String(index)}`;
  });

  const torrentInodes = new Map<string, Set<string>>();

  for (let tIndex = 0; tIndex < torrentCount; tIndex += 1) {
    const generated = appendTorrentFiles(
      trial,
      tIndex,
      itemCount,
      itemPaths,
      nextIno,
      files,
      random,
    );

    torrentInodes.set(generated.hash, generated.inoSet);
    torrents.push(generated.torrent);
  }

  // Equal inode number on a second device (dev=2) and an optional external link
  // (nlink=2 without a second observed path) must remain isolated from dev=1.
  const crossDeviceIno = 1;
  files.push({
    dev: 2,
    ino: crossDeviceIno,
    nlink: trial % 7 === 0 ? 2 : 1,
    path: `${itemPaths[0] ?? ""}/lone.mkv`,
    size: 2_000_000,
  });

  if (trial % 5 === 0) {
    files.push({
      dev: 1,
      ino: nextIno.value,
      nlink: 1,
      path: `${DOWNLOADS_COMPLETE}/untracked_${String(trial)}.mkv`,
      size: 500_000,
    });
  }

  const snapshot: MediaSnapshot = {
    downloadsCompleteDir: DOWNLOADS_COMPLETE,
    downloadsSoulseekDir: DOWNLOADS_SOULSEEK,
    files,
    libraries: LIBRARIES,
    torrents,
  };

  return {
    snapshot,
    targetPath: itemPaths[0] ?? "/persist/media/movies/Item_0",
    torrentInodes,
  };
};

const logicalBytes = (files: readonly FileEntry[]) => {
  const inodes = new Map<string, number>();

  for (const file of files) {
    const inode = `${file.dev}:${file.ino}`;
    if (!inodes.has(inode)) inodes.set(inode, file.size);
  }

  let bytes = 0;
  for (const size of inodes.values()) bytes += size;
  return bytes;
};

test("classifyMediaGraph distinguishes hardlinks, copies, orphans, untracked files, and soulseek", () => {
  const snapshot: MediaSnapshot = {
    downloadsCompleteDir: DOWNLOADS_COMPLETE,
    downloadsSoulseekDir: DOWNLOADS_SOULSEEK,
    files: [
      {
        dev: 1,
        ino: 10,
        nlink: 2,
        path: `${DOWNLOADS_COMPLETE}/MovieA/movie.mkv`,
        size: 5_000_000,
      },
      {
        dev: 1,
        ino: 10,
        nlink: 2,
        path: "/persist/media/movies/Movie A (2024)/Movie A.mkv",
        size: 5_000_000,
      },
      {
        dev: 1,
        ino: 20,
        nlink: 1,
        path: `${DOWNLOADS_COMPLETE}/Copied/ep1.mkv`,
        size: 3_000_000,
      },
      {
        dev: 1,
        ino: 21,
        nlink: 1,
        path: "/persist/media/tv/Show B/ep1.mkv",
        size: 3_000_000,
      },
      {
        dev: 1,
        ino: 30,
        nlink: 1,
        path: `${DOWNLOADS_COMPLETE}/OrphanPack/file.mkv`,
        size: 8_000_000,
      },
      {
        dev: 1,
        ino: 40,
        nlink: 1,
        path: `${DOWNLOADS_COMPLETE}/.stale.parts`,
        size: 500,
      },
      {
        dev: 1,
        ino: 50,
        nlink: 1,
        path: `${DOWNLOADS_SOULSEEK}/failed_imports/bad/01.flac`,
        size: 2_000_000,
      },
      {
        dev: 1,
        ino: 51,
        nlink: 1,
        path: `${DOWNLOADS_SOULSEEK}/AlbumX/01.flac`,
        size: 1_500_000,
      },
    ],
    libraries: LIBRARIES,
    torrents: [
      makeTorrent(
        "aaaa1111",
        "MovieA",
        `${DOWNLOADS_COMPLETE}/MovieA`,
        5_000_000,
      ),
      makeTorrent(
        "bbbb2222",
        "Copied",
        `${DOWNLOADS_COMPLETE}/Copied`,
        3_000_000,
        "tv-sonarr",
      ),
      makeTorrent(
        "cccc3333",
        "OrphanPack",
        `${DOWNLOADS_COMPLETE}/OrphanPack`,
        8_000_000,
        "",
      ),
    ],
  };

  const report = classifyMediaGraph(snapshot);
  const movies = report.libraries.find((item) => item.name === "movies");
  const tv = report.libraries.find((item) => item.name === "tv");
  assert.ok(movies !== undefined && tv !== undefined);
  assert.equal(movies.linkedBytes, 5_000_000);
  assert.equal(movies.suspectedCopies.length, 0);
  assert.deepEqual(movies.entries[0]?.torrentHashes, ["aaaa1111"]);
  assert.equal(tv.libraryOnlyBytes, 3_000_000);
  assert.equal(tv.suspectedCopies.length, 1);
  assert.deepEqual(
    report.orphanTorrents.map((item) => item.hash),
    ["cccc3333", "bbbb2222"],
  );
  assert.equal(report.untrackedDownloads.length, 1);
  assert.equal(report.soulseek.failedImportsBytes, 2_000_000);
  assert.equal(report.soulseek.leftovers.length, 1);
  assert.equal(report.totalUniqueBytes, 22_500_500);
});

test("planPathRemoval enforces strict containment and protects shared season-pack torrents", () => {
  const snapshot: MediaSnapshot = {
    downloadsCompleteDir: DOWNLOADS_COMPLETE,
    downloadsSoulseekDir: DOWNLOADS_SOULSEEK,
    files: [
      {
        dev: 1,
        ino: 100,
        nlink: 2,
        path: `${DOWNLOADS_COMPLETE}/Pack/ep1.mkv`,
        size: 4_000_000,
      },
      {
        dev: 1,
        ino: 101,
        nlink: 2,
        path: `${DOWNLOADS_COMPLETE}/Pack/ep2.mkv`,
        size: 4_500_000,
      },
      {
        dev: 1,
        ino: 100,
        nlink: 2,
        path: "/persist/media/tv/ShowA/ep1.mkv",
        size: 4_000_000,
      },
      {
        dev: 1,
        ino: 101,
        nlink: 2,
        path: "/persist/media/tv/ShowB/ep2.mkv",
        size: 4_500_000,
      },
    ],
    libraries: LIBRARIES,
    torrents: [
      makeTorrent(
        "pack1111",
        "Pack",
        `${DOWNLOADS_COMPLETE}/Pack`,
        8_500_000,
        "tv-sonarr",
      ),
    ],
  };

  for (const badPath of [
    "",
    "relative/path",
    "/persist/media/movies",
    "/persist/media/movies/",
    "/persist/media/movies/../tv/ShowA",
    "/persist/media/podcasts/SomePod",
    "/persist/media/downloads/complete/Pack",
    "/etc/passwd",
  ]) {
    const rejected = planPathRemoval(snapshot, badPath);
    assert.equal(rejected.ok, false, `expected failure for ${badPath}`);
  }

  const shared = planPathRemoval(snapshot, "/persist/media/tv/ShowA");
  assert.equal(shared.ok, true);
  assert.equal(shared.plan.deleteTorrents.length, 0);
  assert.equal(shared.plan.keptSharedTorrents.length, 1);
  assert.equal(shared.plan.keptSharedTorrents[0]?.torrent.hash, "pack1111");
  assert.equal(shared.plan.reclaimedBytes, 0);

  const nonOrphan = planOrphanTorrentRemoval(snapshot, "pack11");
  assert.equal(nonOrphan.ok, false);
});

const assertTrialInvariants = (
  trial: number,
  snapshot: MediaSnapshot,
  targetPath: string,
  torrentInodes: ReadonlyMap<string, ReadonlySet<string>>,
): void => {
  const seedLabel = `seed=0xfeed2026 trial=${String(trial)}`;
  const result = planPathRemoval(snapshot, targetPath);
  assert.equal(result.ok, true, seedLabel);
  const { plan } = result;

  const targetInodes = new Set(
    snapshot.files
      .filter((file) => file.path.startsWith(`${targetPath}/`))
      .map((file) => inodeKey(file.dev, file.ino)),
  );

  const keptLibraryInodes = new Set(
    snapshot.files
      .filter(
        (file) =>
          LIBRARIES.some((root) => file.path.startsWith(`${root.path}/`)) &&
          !file.path.startsWith(`${targetPath}/`),
      )
      .map((file) => inodeKey(file.dev, file.ino)),
  );

  const deletedHashes = new Set(plan.deleteTorrents.map((item) => item.hash));

  const sharedHashes = new Set(
    plan.keptSharedTorrents.map((item) => item.torrent.hash),
  );

  for (const torrent of snapshot.torrents) {
    const tInodes = torrentInodes.get(torrent.hash) ?? new Set<string>();
    const isTouchesTarget = [...tInodes].some((key) => targetInodes.has(key));

    const isTouchesKept = [...tInodes].some((key) =>
      keptLibraryInodes.has(key),
    );

    assert.equal(
      deletedHashes.has(torrent.hash),
      isTouchesTarget && !isTouchesKept,
      seedLabel,
    );
    assert.equal(
      sharedHashes.has(torrent.hash),
      isTouchesTarget && isTouchesKept,
      seedLabel,
    );
    assert.equal(
      planOrphanTorrentRemoval(snapshot, torrent.hash).ok,
      !(isTouchesTarget || isTouchesKept),
      seedLabel,
    );
  }

  const beforeUnique = logicalBytes(snapshot.files);
  assert.equal(classifyMediaGraph(snapshot).totalUniqueBytes, beforeUnique);

  const deletedDirectories = new Set(
    plan.deleteTorrents.map((item) => item.contentPath),
  );

  const remainingFiles = snapshot.files.filter(
    (file) =>
      !file.path.startsWith(`${targetPath}/`) &&
      [...deletedDirectories].every(
        (directory) =>
          !(file.path === directory || file.path.startsWith(`${directory}/`)),
      ),
  );

  const totalByInode = countByInode(snapshot.files);

  const externalSurviving = (keptFiles: readonly FileEntry[]) => {
    const keptByInode = countByInode(keptFiles);
    const seen = new Set<string>();
    let sum = 0;

    for (const file of snapshot.files) {
      const key = inodeKey(file.dev, file.ino);
      if (seen.has(key)) continue;
      seen.add(key);

      if (
        (keptByInode.get(key) ?? 0) === 0 &&
        (totalByInode.get(key) ?? 0) < file.nlink
      ) {
        sum += file.size;
      }
    }

    return sum;
  };

  const afterUnique = logicalBytes(remainingFiles);
  assert.deepEqual(
    planPathRemoval(
      {
        ...snapshot,
        files: snapshot.files.toReversed(),
        torrents: snapshot.torrents.toReversed(),
      },
      targetPath,
    ),
    result,
    seedLabel,
  );

  assert.equal(
    plan.reclaimedBytes,
    beforeUnique - afterUnique - externalSurviving(remainingFiles),
    seedLabel,
  );
  const retained = planPathRemoval(snapshot, targetPath, true);
  assert.ok(retained.ok, seedLabel);
  assert.deepEqual(retained.plan.deleteTorrents, [], seedLabel);

  const nonTargetFiles = snapshot.files.filter(
    (file) => !file.path.startsWith(`${targetPath}/`),
  );

  assert.equal(
    retained.plan.reclaimedBytes,
    beforeUnique -
      logicalBytes(nonTargetFiles) -
      externalSurviving(nonTargetFiles),
    seedLabel,
  );

  // Monotonicity: adding a retained library link cannot enable deletion, and
  // shifting a touched torrent to an unstable or overlapping state must fail closed.
  const deletable = plan.deleteTorrents[0];
  if (deletable === undefined) return;

  const linked = snapshot.files.find(
    (f) =>
      f.path.startsWith(`${targetPath}/`) &&
      (torrentInodes.get(deletable.hash)?.has(inodeKey(f.dev, f.ino)) ?? false),
  );

  if (linked !== undefined) {
    const augmented = planPathRemoval(
      {
        ...snapshot,
        files: [
          ...snapshot.files,
          {
            ...linked,
            nlink: linked.nlink + 1,
            path: "/persist/media/tv/ExtraKept/extra.mkv",
          },
        ],
      },
      targetPath,
    );

    assert.ok(augmented.ok, seedLabel);
    assert.ok(
      augmented.plan.deleteTorrents.every((t) => t.hash !== deletable.hash),
      seedLabel,
    );
  }

  const unstable = planPathRemoval(
    {
      ...snapshot,
      torrents: snapshot.torrents.map((t) =>
        t.hash === deletable.hash ? { ...t, state: "downloading" } : t,
      ),
    },
    targetPath,
  );

  assert.equal(unstable.ok, false, seedLabel);

  const overlapping = planPathRemoval(
    {
      ...snapshot,
      torrents: [
        ...snapshot.torrents,
        {
          ...deletable,
          contentPath: `${deletable.contentPath}/sub`,
          hash: `${deletable.hash}ff`,
        },
      ],
    },
    targetPath,
  );

  assert.equal(overlapping.ok, false, seedLabel);
};

test("property: planPathRemoval satisfies zero-collateral, shared-protection, and exact byte invariants", () => {
  const random = mulberry32(0xfe_ed_20_26);

  for (let trial = 0; trial < 200; trial += 1) {
    const { snapshot, targetPath, torrentInodes } = generateTrialSnapshot(
      trial,
      random,
    );

    assertTrialInvariants(trial, snapshot, targetPath, torrentInodes);
  }
});

test("orphan deletion requires complete, stable, uniquely owned files", () => {
  const file = {
    dev: 1,
    ino: 2,
    nlink: 1,
    path: DOWNLOADS_COMPLETE + "/item",
    size: 100,
  };

  const t = makeTorrent("abcdef01", "item", file.path, 100);

  const s = {
    downloadsCompleteDir: DOWNLOADS_COMPLETE,
    downloadsSoulseekDir: DOWNLOADS_SOULSEEK,
    files: [file],
    libraries: LIBRARIES,
    torrents: [t],
  };

  const ok = (value: MediaSnapshot) =>
    planOrphanTorrentRemoval(value, t.hash).ok;

  assert.ok(ok(s));

  for (const files of [[], [{ ...file, nlink: 2 }], [{ ...file, size: 99 }]]) {
    assert.equal(ok({ ...s, files }), false);
  }

  for (const change of [
    { state: "moving" },
    { state: "checkingUP" },
    { amountLeft: 1 },
    { contentPath: DOWNLOADS_COMPLETE },
  ]) {
    assert.equal(ok({ ...s, torrents: [{ ...t, ...change }] }), false);
  }

  assert.equal(ok({ ...s, torrents: [t, { ...t, hash: "12345678" }] }), false);
  const other = { ...file, path: "/persist/media/books/b" };
  assert.ok(ok({ ...s, files: [file, { ...other, dev: 2 }] }));
  assert.equal(
    ok({
      ...s,
      files: [
        { ...file, nlink: 2 },
        { ...other, nlink: 2 },
      ],
    }),
    false,
  );
});
