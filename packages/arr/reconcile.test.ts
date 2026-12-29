// Unit and invariant tests for arr-reconcile.ts against evaluated targets:
// duplicate-app pruning, proxy/indexer/Torrent-Indexer BR convergence, write
// ordering, masked-field drift, and the lidarr app reconcile with URL
// normalization warnings.

import assert from "node:assert/strict";
import { test } from "node:test";

import { isRecord } from "../ts-lib/guards.ts";
import { reconcileApp } from "./app.ts";
import { getField, prowlarrHosts } from "./fields.ts";
import { indexerIdentityKey, reconcileProwlarr, withTag } from "./prowlarr.ts";
import { parseTargets } from "./targets.ts";
import { captureLogs, FakeClient, testTargets } from "./test-support.ts";

const keys: Record<string, string> = {
  prowlarr: "prowlarr-key",
  ...Object.fromEntries(
    Object.keys(testTargets.apps).map((app) => [app, `${app}-key`]),
  ),
};

const hosts = prowlarrHosts(
  testTargets.prowlarrUrl,
  testTargets.prowlarrDomain,
);

const prowlarrStore = () => ({
  applications: [
    {
      fields: [
        { name: "prowlarrUrl", value: "https://prowlarr.aset.love" },
        { name: "baseUrl", value: "https://radarr.aset.love" },
        { name: "apiKey", privacy: "apiKey", value: "********" },
        { name: "syncCategories", value: [2000] },
      ],
      id: 1,
      implementation: "Radarr",
      name: "Radarr",
      syncLevel: "addOnly",
    },
    {
      fields: [
        { name: "prowlarrUrl", value: "https://prowlarr.aset.love" },
        { name: "baseUrl", value: "https://radarr.aset.love" },
        { name: "apiKey", privacy: "apiKey", value: "********" },
      ],
      id: 2,
      implementation: "Radarr",
      name: "Radarr (stale)",
      syncLevel: "addOnly",
    },
  ],
  "applications/schema": ["Radarr", "Sonarr", "Readarr", "Lidarr"].map(
    (implementation) => ({
      fields: [
        { name: "prowlarrUrl", value: "" },
        { name: "baseUrl", value: "" },
        { name: "apiKey", privacy: "apiKey", value: "" },
      ],
      implementation,
    }),
  ),
  appprofile: [{ id: 1, name: "Standard" }],
  indexer: [
    {
      fields: [],
      id: 9,
      implementation: "Torznab",
      name: "Torrent-Indexer BR",
    },
    {
      definitionName: "limetorrents",
      fields: [],
      id: 2,
      implementation: "Cardigann",
      name: "LimeTorrents",
    },
    {
      definitionName: "eztv",
      fields: [],
      id: 5,
      implementation: "Cardigann",
      name: "EZTV",
    },
  ],
  "indexer/schema": [
    {
      appProfileId: 0,
      enable: true,
      fields: [
        { name: "baseUrl", value: "https://feed.animetosho.org" },
        { name: "apiPath", value: "/api" },
      ],
      implementation: "Torznab",
      name: "AnimeTosho",
      tags: [],
    },
    {
      appProfileId: 0,
      enable: true,
      fields: [
        { name: "baseUrl", value: "" },
        { name: "apiPath", value: "/api" },
      ],
      implementation: "Torznab",
      name: "Generic Torznab",
      tags: [],
    },
    {
      appProfileId: 0,
      definitionName: "0daykie",
      enable: true,
      fields: [{ name: "definitionFile", value: "0daykie" }],
      implementation: "Cardigann",
    },
    {
      appProfileId: 0,
      definitionName: "torrent-indexer",
      enable: true,
      fields: [
        { name: "definitionFile", value: "torrent-indexer" },
        { name: "indexer", value: 5 },
      ],
      implementation: "Cardigann",
    },
    {
      appProfileId: 0,
      definitionName: "extto",
      enable: true,
      fields: [{ name: "definitionFile", value: "extto" }],
      implementation: "Cardigann",
      tags: [],
    },
    {
      appProfileId: 0,
      definitionName: "Knaben",
      enable: true,
      fields: [],
      implementation: "Knaben",
      tags: [],
    },
    {
      appProfileId: 0,
      definitionName: "1337x",
      enable: true,
      fields: [{ name: "definitionFile", value: "1337x" }],
      implementation: "Cardigann",
      tags: [],
    },
  ],
  indexerproxy: [
    {
      fields: [{ name: "host", value: "http://127.0.0.1:8191/" }],
      id: 1,
      implementation: "FlareSolverr",
      tags: [9],
    },
  ],
  tag: [],
});

const lidarrStore = () => ({
  downloadclient: [
    {
      enable: false,
      fields: [
        { name: "host", value: "old" },
        { name: "port", value: 8080 },
        { name: "useSsl", value: true },
        { name: "urlBase", value: "/x" },
        { name: "musicCategory", value: "" },
      ],
      id: 1,
      implementation: "QBittorrent",
    },
  ],
  indexer: [
    {
      enable: false,
      enableRss: false,
      fields: [
        { name: "baseUrl", value: `https://${testTargets.prowlarrDomain}/1/` },
        { name: "apiKey", value: "********" },
      ],
      id: 5,
      implementation: "Torznab",
    },
    {
      enable: true,
      fields: [
        { name: "baseUrl", value: "http://unknown.example/7" },
        { name: "apiKey", value: "********" },
      ],
      id: 7,
      implementation: "Torznab",
    },
  ],
  "indexer/schema": [
    {
      fields: [
        { name: "baseUrl", value: "" },
        { name: "apiPath", value: "/api" },
        { name: "apiKey", value: "" },
        { name: "categories", value: [] },
      ],
      implementation: "Torznab",
    },
  ],
  metadataprofile: [
    {
      id: 3,
      name: "Standard",
      primaryAlbumTypes: [
        { albumType: { id: 0, name: "Album" }, allowed: true },
        { albumType: { id: 1, name: "EP" }, allowed: false },
        { albumType: { id: 2, name: "Single" }, allowed: false },
      ],
      releaseStatuses: [
        { allowed: true, releaseStatus: { id: 0, name: "Official" } },
        { allowed: false, releaseStatus: { id: 2, name: "Bootleg" } },
      ],
      secondaryAlbumTypes: [
        { albumType: { id: 0, name: "Studio" }, allowed: true },
        { albumType: { id: 1, name: "Compilation" }, allowed: false },
        { albumType: { id: 2, name: "Soundtrack" }, allowed: false },
        { albumType: { id: 6, name: "Live" }, allowed: false },
        { albumType: { id: 7, name: "Remix" }, allowed: false },
        { albumType: { id: 9, name: "Mixtape/Street" }, allowed: false },
        { albumType: { id: 10, name: "Demo" }, allowed: false },
      ],
    },
  ],
  qualityprofile: [
    {
      cutoff: 4,
      cutoffFormatScore: 0,
      formatItems: [],
      id: 1,
      items: [
        { allowed: false, items: [], quality: { id: 2, name: "MP3-VBR-V0" } },
        { allowed: true, items: [], quality: { id: 4, name: "MP3-320" } },
        { allowed: false, items: [], quality: { id: 6, name: "FLAC" } },
      ],
      minFormatScore: 0,
      name: "Standard",
      upgradeAllowed: false,
    },
  ],
  rootFolder: [],
});

const lidarrQualitySchema = () => ({
  cutoff: 0,
  cutoffFormatScore: 0,
  formatItems: [],
  items: [
    { allowed: false, items: [], quality: { id: 2, name: "MP3-VBR-V0" } },
    { allowed: false, items: [], quality: { id: 4, name: "MP3-320" } },
    { allowed: false, items: [], quality: { id: 6, name: "FLAC" } },
    { allowed: false, items: [], quality: { id: 7, name: "ALAC" } },
    { allowed: false, items: [], quality: { id: 11, name: "AAC-320" } },
    { allowed: false, items: [], quality: { id: 12, name: "AAC-VBR" } },
    { allowed: false, items: [], quality: { id: 21, name: "FLAC 24bit" } },
    { allowed: false, items: [], quality: { id: 37, name: "ALAC 24bit" } },
  ],
  minFormatScore: 0,
  name: "",
  upgradeAllowed: false,
});

test("reconcileProwlarr converges duplicates, proxy + tag, and declared indexers", async () => {
  const client = new FakeClient(prowlarrStore());

  const { lines, result: changes } = await captureLogs(() =>
    reconcileProwlarr(client, testTargets, keys),
  );

  assert.ok(changes > 0);

  const flareTag = (client.store.get("tag") ?? []).find(
    (tag) => tag["label"] === "flaresolverr",
  );

  assert.ok(flareTag !== undefined && typeof flareTag["id"] === "number");
  assert.deepEqual(client.store.get("indexerproxy")?.[0]?.["tags"], [
    9,
    flareTag["id"],
  ]);
  const indexers = client.store.get("indexer") ?? [];
  const bitmagnet = indexers.find((indexer) => indexer["name"] === "BitMagnet");
  assert.ok(bitmagnet !== undefined);
  assert.equal(bitmagnet["implementation"], "Torznab");
  assert.equal(
    getField(bitmagnet, "baseUrl"),
    "http://127.0.0.1:24333/torznab",
  );
  assert.equal(getField(bitmagnet, "apiPath"), "/api");
  assert.equal(bitmagnet["enable"], true);
  assert.deepEqual(bitmagnet["tags"], []);

  // Explicitly removed malware/broken definitions are pruned while user-managed
  // indexers (LimeTorrents) stay intact.
  assert.equal(
    indexers.find((indexer) => indexer["definitionName"] === "eztv"),
    undefined,
  );
  assert.ok(
    indexers.some((indexer) => indexer["definitionName"] === "limetorrents"),
  );

  const ti = indexers.find(
    (indexer) => indexer["name"] === "Torrent-Indexer BR",
  );

  assert.ok(ti !== undefined);
  assert.equal(ti["appProfileId"], 1);
  assert.equal(ti["enable"], true);
  assert.equal(getField(ti, "definitionFile"), "torrent-indexer");
  assert.equal(ti["tags"], undefined);

  const extension = indexers.find(
    (indexer) => indexer["name"] === "EXT Torrents",
  );

  assert.ok(extension !== undefined);
  assert.equal(extension["enable"], true);
  assert.deepEqual(extension["tags"], [flareTag["id"]]);

  const knaben = indexers.find((indexer) => indexer["name"] === "Knaben");
  assert.ok(knaben !== undefined);
  assert.equal(knaben["implementation"], "Knaben");
  assert.equal(knaben["enable"], true);
  assert.deepEqual(knaben["tags"], [flareTag["id"]]);

  const leet = indexers.find((indexer) => indexer["name"] === "1337x");
  assert.ok(leet !== undefined);
  assert.equal(leet["enable"], true);
  assert.deepEqual(leet["tags"], [flareTag["id"]]);

  // Optional upstream Cardigann indexer missing from schema skips cleanly.
  assert.equal(
    indexers.find((indexer) => indexer["name"] === "YTS"),
    undefined,
  );
  assert.ok(
    lines.some(
      (line) =>
        line.includes("skipping indexer YTS") &&
        line.includes("schema unavailable"),
    ),
  );

  // Created disabled first (CreateProvider runs live Test() when enabled),
  // then enabled via PUT.
  assert.ok(
    client.writes.some(
      (write) =>
        write.method === "POST" &&
        write.path === "indexer" &&
        isRecord(write.payload) &&
        write.payload["enable"] === false,
    ),
  );

  const appWrite = client.writes.findIndex((write) =>
    write.path.startsWith("applications"),
  );

  const indexerWrite = client.writes.findIndex((write) =>
    write.path.startsWith("indexer/"),
  );

  assert.ok(appWrite !== -1 && indexerWrite !== -1 && appWrite < indexerWrite);
  assert.deepEqual(
    getField(client.store.get("applications")?.[0] ?? {}, "syncCategories"),
    [2000],
  );
  assert.equal(
    (client.store.get("applications") ?? []).length,
    Object.keys(testTargets.apps).length,
  );
});

test("reconcileProwlarr fails closed when a required indexer schema is missing", async () => {
  const store = prowlarrStore();
  store["indexer/schema"] = store["indexer/schema"].filter(
    (schema) => schema["implementation"] !== "Knaben",
  );
  const client = new FakeClient(store);
  await assert.rejects(
    captureLogs(() => reconcileProwlarr(client, testTargets, keys)),
    /indexer schema missing for Knaben/,
  );
});

test("reconcileProwlarr second run is idempotent and counts FlareSolverr proxy drift", async () => {
  const client = new FakeClient(prowlarrStore());
  await captureLogs(() => reconcileProwlarr(client, testTargets, keys));
  client.writes.length = 0;

  const { result: changes } = await captureLogs(() =>
    reconcileProwlarr(client, testTargets, keys),
  );

  assert.equal(changes, 0);
  assert.ok(client.writes.length > 0);
  assert.ok(
    client.writes.every((write) => write.path.startsWith("applications/")),
  );

  // Mutating only the FlareSolverr proxy host must report a change so
  // ApplicationIndexerSync still fires.
  const proxy = client.store.get("indexerproxy")?.[0];
  assert.ok(proxy !== undefined);
  (proxy["fields"] as { name: string; value: unknown }[])[0] = {
    name: "host",
    value: "http://127.0.0.1:9999/",
  };

  const { result: proxyOnlyChanges } = await captureLogs(() =>
    reconcileProwlarr(client, testTargets, keys),
  );

  assert.equal(proxyOnlyChanges, 1);
});

test("reconcileProwlarr pruning never wipes UI-managed Cardigann indexers on generic names", async () => {
  const client = new FakeClient(prowlarrStore());
  await captureLogs(() =>
    reconcileProwlarr(
      client,
      { ...testTargets, removedProwlarrIndexers: ["cardigann", "eztv"] },
      keys,
    ),
  );
  const indexers = client.store.get("indexer") ?? [];
  assert.equal(
    indexers.find((entry) => entry["definitionName"] === "eztv"),
    undefined,
  );
  assert.ok(
    indexers.some((entry) => entry["definitionName"] === "limetorrents"),
  );
});

test("reconcileApp normalizes indexers, pins clients, converges media management and naming, and is idempotent", async () => {
  const client = new FakeClient(lidarrStore(), {
    "config/mediamanagement": {
      autoUnmonitorPreviouslyDownloadedTracks: false,
      copyUsingHardlinks: false,
      deleteEmptyFolders: false,
      id: 1,
      recycleBin: "/keep-me",
    },
    "config/naming": {
      artistFolderFormat: "{Artist Name}",
      colonReplacementFormat: 4,
      id: 1,
      multiDiscTrackFormat: "{track:00} {Track Title}",
      renameTracks: false,
      replaceIllegalCharacters: false,
      standardTrackFormat: "{track:00} {Track Title}",
    },
    "qualityprofile/schema": lidarrQualitySchema(),
  });

  const lidarr = testTargets.apps["lidarr"];
  assert.ok(lidarr !== undefined);

  const { lines, result: mutations } = await captureLogs(() =>
    reconcileApp(
      client,
      "lidarr",
      lidarr,
      testTargets,
      hosts,
      keys["prowlarr"] ?? "",
      2,
    ),
  );

  // metadataProfile + qualityProfile + rootFolder + downloadclient + mediaManagement + naming + normalized indexer + LimeTorrents
  assert.equal(mutations, 8);

  const createdAllInOne = (client.store.get("qualityprofile") ?? []).find(
    (profile) => profile["name"] === "All-in-One",
  );

  assert.ok(createdAllInOne !== undefined);
  assert.equal(
    client.store.get("rootFolder")?.[0]?.["defaultQualityProfileId"],
    createdAllInOne["id"],
  );
  assert.ok(lines.some((line) => line.includes("normalizing")));
  assert.ok(
    lines.some(
      (line) =>
        line.includes("is not a known Prowlarr listener") &&
        line.includes("unknown.example"),
    ),
  );

  const unknown = (client.store.get("indexer") ?? []).find(
    (indexer) => indexer["id"] === 7,
  );

  assert.ok(unknown !== undefined);
  assert.equal(getField(unknown, "baseUrl"), "http://unknown.example/7");
  assert.equal(
    getField(client.store.get("downloadclient")?.[0] ?? {}, "musicCategory"),
    "music",
  );
  assert.deepEqual(client.singletons.get("config/mediamanagement"), {
    autoUnmonitorPreviouslyDownloadedTracks: true,
    copyUsingHardlinks: true,
    deleteEmptyFolders: true,
    id: 1,
    recycleBin: "/keep-me",
  });
  assert.deepEqual(client.singletons.get("config/naming"), {
    artistFolderFormat: "{Artist Name}",
    colonReplacementFormat: 4,
    id: 1,
    multiDiscTrackFormat:
      "{Album Title} ({Release Year})/{Medium Format} {medium:00}/{Artist Name} - {Album Title} - {track:00} - {Track Title}",
    renameTracks: true,
    replaceIllegalCharacters: true,
    standardTrackFormat:
      "{Album Title} ({Release Year})/{Artist Name} - {Album Title} - {track:00} - {Track Title}",
  });
  assert.ok(
    (client.store.get("indexer") ?? []).some((indexer) =>
      String(indexer["name"] ?? "").includes("LimeTorrents"),
    ),
  );
  assert.ok(
    client.writes.some(
      (write) =>
        write.method === "POST" &&
        write.path === "indexer" &&
        isRecord(write.payload) &&
        write.payload["enableRss"] === false,
    ),
  );

  client.writes.length = 0;

  const { result: secondMutations } = await captureLogs(() =>
    reconcileApp(
      client,
      "lidarr",
      lidarr,
      testTargets,
      hosts,
      "rotated-prowlarr-key",
      2,
    ),
  );

  // Converged run reports zero mutations but still pushes the masked apiKey,
  // so a rotated Prowlarr key reaches every synced indexer.
  assert.equal(secondMutations, 0);

  const syncedIndexers = (client.store.get("indexer") ?? []).filter(
    (indexer) => indexer["id"] !== 7,
  );

  assert.ok(syncedIndexers.length >= 2);
  assert.ok(
    client.writes.every(
      (write) =>
        write.method === "PUT" &&
        write.path.startsWith("indexer/") &&
        isRecord(write.payload) &&
        getField(write.payload, "apiKey") === "rotated-prowlarr-key",
    ),
    `unexpected writes on second run: ${JSON.stringify(client.writes)}`,
  );
  const writtenPaths = new Set(client.writes.map((write) => write.path));
  assert.ok(!writtenPaths.has("indexer/7"));

  for (const indexer of syncedIndexers) {
    assert.ok(writtenPaths.has(`indexer/${String(indexer["id"])}`));
  }
});

test("parseTargets accepts valid targets and fails closed on malformed fields", () => {
  assert.deepEqual(parseTargets(structuredClone(testTargets)), testTargets);
  assert.throws(() => parseTargets(null), /expected object/);
  assert.throws(
    () => parseTargets({ ...testTargets, apps: {} }),
    /missing apps/,
  );
  assert.throws(
    () =>
      parseTargets({
        ...testTargets,
        qbittorrent: { ...testTargets.qbittorrent, port: 0 },
      }),
    /TCP port/,
  );
  assert.throws(
    () =>
      parseTargets({
        ...testTargets,
        apps: {
          radarr: {
            apiVersion: "v3",
            category: "radarr",
            rootFolder: "/persist/media/movies",
            url: "http://127.0.0.1:24878",
          },
        },
      }),
    /category and categoryField/,
  );
  assert.throws(
    () =>
      parseTargets({
        ...testTargets,
        apps: {
          lidarr: {
            ...testTargets.apps.lidarr,
            naming: "invalid",
          },
        },
      }),
    /apps\.lidarr\.naming: expected object/,
  );
  assert.throws(
    () => parseTargets({ ...testTargets, prowlarrIndexers: [] }),
    /missing prowlarrIndexers/,
  );
  assert.throws(
    () =>
      parseTargets({
        ...testTargets,
        prowlarrIndexers: [
          {
            flaresolverr: false,
            implementation: "Cardigann",
            name: "Broken",
            required: true,
          },
        ],
      }),
    /prowlarrIndexers\[0\]\.definitionName/,
  );
  assert.throws(
    () =>
      parseTargets({
        ...testTargets,
        prowlarrIndexers: [
          {
            flaresolverr: false,
            implementation: "Knaben",
            name: "Knaben",
            required: true,
          },
          {
            flaresolverr: false,
            implementation: "Knaben",
            name: "knaben",
            required: true,
          },
        ],
      }),
    /duplicate prowlarrIndexer name/,
  );
  assert.throws(
    () =>
      parseTargets({
        ...testTargets,
        prowlarrIndexers: [
          {
            definitionName: "yts",
            flaresolverr: true,
            implementation: "Cardigann",
            name: "YTS A",
            required: false,
          },
          {
            definitionName: "YTS",
            flaresolverr: true,
            implementation: "Cardigann",
            name: "YTS B",
            required: false,
          },
        ],
      }),
    /duplicate prowlarrIndexer identity/,
  );
  assert.throws(
    () =>
      parseTargets({
        ...testTargets,
        prowlarrIndexers: [
          {
            definitionName: "eztv",
            flaresolverr: true,
            implementation: "Cardigann",
            name: "EZTV",
            required: false,
          },
        ],
        removedProwlarrIndexers: ["EZTV"],
      }),
    /also listed in removedProwlarrIndexers/,
  );
  assert.throws(
    () =>
      parseTargets({
        ...testTargets,
        removedProwlarrIndexers: ["Cardigann"],
      }),
    /refusing generic implementation/,
  );
  assert.throws(
    () =>
      parseTargets({
        ...testTargets,
        removedProwlarrIndexers: ["torznab"],
      }),
    /refusing generic implementation/,
  );
  assert.throws(
    () =>
      parseTargets({
        ...testTargets,
        removedProwlarrIndexers: ["knaben"],
      }),
    /also listed in removedProwlarrIndexers/,
  );
  assert.throws(
    () =>
      parseTargets({
        ...testTargets,
        apps: {
          ...testTargets.apps,
          readarr: {
            ...testTargets.apps.readarr,
            metadataProfiles: [{ minPopualrity: 10, name: "Standard" }],
          },
        },
      }),
    /unknown Readarr field 'minPopualrity'/,
  );
});

const createNextInt = (seed: number): ((max: number) => number) => {
  let state = seed;

  return (max: number): number => {
    state = Math.trunc(state + 0x6d_2b_79_f5);
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return Math.floor((((t ^ (t >>> 14)) >>> 0) / 4_294_967_296) * max);
  };
};

test("property: withTag is set-union idempotent across boundary tag shapes", () => {
  const nextInt = createNextInt(0x20_26_12_27);

  assert.deepEqual(withTag({}, 5), [5]);
  assert.deepEqual(withTag({ tags: "invalid" }, 5), [5]);
  assert.deepEqual(withTag({ tags: [5, 5, 2, 2] }, 5), [5, 2]);

  for (let index = 0; index < 200; index += 1) {
    const length = nextInt(8);
    const rawTags: unknown[] = [];

    for (let position = 0; position < length; position += 1) {
      rawTags.push(nextInt(5) === 0 ? "ignored" : nextInt(10));
    }

    const tagId = nextInt(12);
    const once = withTag({ tags: rawTags }, tagId);
    const twice = withTag({ tags: once }, tagId);
    assert.deepEqual(twice, once);
    assert.ok(once.includes(tagId));
    assert.equal(new Set(once).size, once.length);

    for (const value of rawTags) {
      if (typeof value === "number") {
        assert.ok(once.includes(value));
      }
    }
  }
});

test("property: indexerIdentityKey is case-, whitespace-, and trailing-slash-invariant", () => {
  const nextInt = createNextInt(0x12_27_20_26);

  const randomCase = (input: string): string =>
    [...input]
      .map((char) =>
        nextInt(2) === 0 ? char.toLowerCase() : char.toUpperCase(),
      )
      .join("");

  const tokens = [
    "yts",
    "extto",
    "1337x",
    "torrent-indexer",
    "nekobt",
    "knaben",
  ];

  for (let index = 0; index < 200; index += 1) {
    const token = `${tokens[nextInt(tokens.length)] ?? "yts"}-${index % 7}`;

    const cardigannA = indexerIdentityKey({
      definitionName: token,
      flaresolverr: true,
      implementation: "Cardigann",
      name: token,
      required: false,
    });

    const cardigannB = indexerIdentityKey({
      definitionName: randomCase(token),
      flaresolverr: false,
      implementation: randomCase("Cardigann"),
      name: "Other",
      required: true,
    });

    assert.equal(cardigannB, cardigannA);
    assert.equal(cardigannA, `cardigann:${token}`);

    const port = 1000 + nextInt(50_000);
    const slashes = "/".repeat(nextInt(6));
    const pad = " ".repeat(nextInt(4));
    const baseUrl = `http://127.0.0.1:${port}/torznab/${token}`;
    const variedBaseUrl = randomCase(baseUrl);

    const torznabA = indexerIdentityKey({
      fields: { baseUrl },
      flaresolverr: false,
      implementation: "Torznab",
      name: "BM",
      required: true,
    });

    const torznabB = indexerIdentityKey({
      fields: {
        baseUrl: `${pad}${variedBaseUrl}${slashes}${pad}`,
      },
      flaresolverr: true,
      implementation: randomCase("Torznab"),
      name: "BM2",
      required: false,
    });

    assert.equal(torznabB, torznabA);
    assert.equal(torznabA, `torznab:${baseUrl}`);

    const nativeA = indexerIdentityKey({
      flaresolverr: true,
      implementation: token,
      name: token,
      required: true,
    });

    const nativeB = indexerIdentityKey({
      flaresolverr: false,
      implementation: randomCase(token),
      name: "Renamed",
      required: false,
    });

    assert.equal(nativeB, nativeA);
    assert.equal(nativeA, token);
  }
});
