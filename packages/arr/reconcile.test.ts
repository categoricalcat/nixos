// Unit and invariant tests for arr-reconcile.ts against evaluated targets:
// additional-instance preservation, proxy/indexer/Torrent-Indexer BR convergence, write
// ordering, masked-field drift, and the lidarr app reconcile with URL
// normalization warnings.

import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";

import type { AppTargets } from "./targets.ts";

import { isRecord } from "../ts-lib/guards.ts";
import { reconcileApp } from "./app.ts";
import { getField, prowlarrHosts } from "./fields.ts";
import { indexerIdentityKey, reconcileProwlarr, withTag } from "./prowlarr.ts";
import { reconcileAll, verifySync } from "./reconcile.ts";
import { type Client } from "./servarr.ts";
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
        { name: "baseUrl", value: testTargets.apps["radarr"]!.url },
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
      enableAutomaticSearch: false,
      enableInteractiveSearch: false,
      enableRss: false,
      fields: [
        { name: "baseUrl", value: "" },
        { name: "apiPath", value: "/api" },
        { name: "apiKey", value: "" },
        { name: "categories", value: [] },
      ],
      implementation: "Torznab",
      supportsRss: true,
      supportsSearch: true,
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

test("reconcileProwlarr preserves additional instances, proxy + tag, and declared indexers", async () => {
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
    Object.keys(testTargets.apps).length + 1,
  );
  assert.ok(
    client.writes.every(
      (w) => !(w.method === "DELETE" && w.path.startsWith("applications/")),
    ),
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

test("ambiguous canonical app ownership prevents mutation", async () => {
  const data = prowlarrStore();
  data.applications.push({ ...data.applications[0]!, id: 999 });
  const client = new FakeClient(data);
  await assert.rejects(
    reconcileProwlarr(client, testTargets, keys),
    /ambiguous/,
  );
  assert.ok(client.writes.every((w) => !w.path.startsWith("applications/")));
});

test("reconcileApp does not inject missing enable property or enable unsupported RSS", async () => {
  const base = lidarrStore();

  const client = new FakeClient(
    {
      ...base,
      indexer: [
        ...base.indexer,
        {
          enableAutomaticSearch: true,
          enableInteractiveSearch: true,
          enableRss: false,
          fields: [
            { name: "baseUrl", value: `${testTargets.prowlarrUrl}/2/` },
            { name: "apiPath", value: "/api" },
            { name: "apiKey", value: "********" },
            { name: "categories", value: [3000] },
          ],
          id: 9,
          implementation: "Torznab",
          name: "LimeTorrents (Prowlarr)",
          supportsRss: false,
          supportsSearch: true,
        },
      ],
    },
    {
      "config/mediamanagement": {
        autoUnmonitorPreviouslyDownloadedTracks: true,
        copyUsingHardlinks: true,
        deleteEmptyFolders: true,
        id: 1,
      },
      "config/naming": {
        artistFolderFormat: "{Artist Name}",
        multiDiscTrackFormat:
          "{Album Title} ({Release Year})/{Medium Format} {medium:00}/{Artist Name} - {Album Title} - {track:00} - {Track Title}",
        renameTracks: true,
        replaceIllegalCharacters: true,
        standardTrackFormat:
          "{Album Title} ({Release Year})/{Artist Name} - {Album Title} - {track:00} - {Track Title}",
      },
      "qualityprofile/schema": lidarrQualitySchema(),
    },
  );

  const lidarr = testTargets.apps["lidarr"]!;
  await captureLogs(() =>
    reconcileApp(client, "lidarr", lidarr, testTargets, hosts, "k", 2),
  );
  client.writes.length = 0;

  const { result: secondMutations } = await captureLogs(() =>
    reconcileApp(client, "lidarr", lidarr, testTargets, hosts, "k", 2),
  );

  assert.equal(secondMutations, 0);
  const ltWrite = client.writes.find((w) => w.path === "indexer/9");
  assert.ok(ltWrite !== undefined && isRecord(ltWrite.payload));
  assert.equal(Object.hasOwn(ltWrite.payload, "enable"), false);
  assert.equal(ltWrite.payload["enableRss"], false);
});

const makeSimpleAppClient = (
  app: "radarr" | "readarr" | "sonarr",
  overrides: { failOn?: string; failStatus?: boolean; stale?: boolean } = {},
): Client => {
  const target: AppTargets = testTargets.apps[app]!;
  const rootKey = target.apiVersion === "v3" ? "rootfolder" : "rootFolder";

  const fake = new FakeClient(
    {
      downloadclient: [
        {
          enable: true,
          fields: [
            { name: "host", value: testTargets.qbittorrent.host },
            { name: "port", value: testTargets.qbittorrent.port },
            { name: "useSsl", value: testTargets.qbittorrent.useSsl },
            { name: "urlBase", value: testTargets.qbittorrent.urlBase },
            { name: target.categoryField!, value: target.category! },
          ],
          id: 1,
          implementation: "QBittorrent",
        },
      ],
      health: [],
      indexer: [
        {
          enableRss: true,
          fields: [
            {
              name: "baseUrl",
              value: overrides.stale
                ? `https://${testTargets.prowlarrDomain}/1/`
                : `${testTargets.prowlarrUrl}/1/`,
            },
            { name: "apiKey", value: "********" },
          ],
          id: 1,
          implementation: "Torznab",
        },
      ],
      metadataprofile: [{ id: 1, name: "Standard" }],
      qualityprofile: [
        {
          cutoff: 1,
          id: 1,
          items: [
            { allowed: true, items: [], quality: { id: 1, name: "EPUB" } },
            { allowed: true, items: [], quality: { id: 2, name: "AZW3" } },
            { allowed: true, items: [], quality: { id: 3, name: "MOBI" } },
            { allowed: true, items: [], quality: { id: 4, name: "PDF" } },
            { allowed: true, items: [], quality: { id: 5, name: "FLAC" } },
            { allowed: true, items: [], quality: { id: 6, name: "M4B" } },
            { allowed: true, items: [], quality: { id: 7, name: "MP3" } },
          ],
          name: "eBook",
          upgradeAllowed: true,
        },
        {
          cutoff: 6,
          id: 2,
          items: [
            { allowed: true, items: [], quality: { id: 5, name: "FLAC" } },
            { allowed: true, items: [], quality: { id: 6, name: "M4B" } },
            { allowed: true, items: [], quality: { id: 7, name: "MP3" } },
          ],
          name: "Spoken",
          upgradeAllowed: true,
        },
      ],
      [rootKey]: [{ id: 1, path: target.rootFolder }],
      "system/status": [{ version: "1.0" }],
    },
    {
      "config/mediamanagement": { id: 1, ...target.mediaManagement },
      ...(target.naming !== undefined && {
        "config/naming": { id: 1, ...target.naming },
      }),
    },
  );

  const { failOn, failStatus = false } = overrides;

  return {
    async req(method, requestPath, payload) {
      const clean = requestPath.split("?", 1)[0] ?? requestPath;

      if (failStatus && clean === "system/status") {
        throw new Error(`connect ECONNREFUSED ${app}`);
      }

      if (failOn !== undefined && clean === failOn) {
        throw new Error(`HTTP 500 on ${app} ${clean}`);
      }

      return await fake.req(method, requestPath, payload);
    },
  };
};

const makeHealthyProwlarr = (
  options: { failStatus?: boolean; syncStatuses?: string[] } = {},
) => {
  const store = prowlarrStore();

  for (const [name, config] of Object.entries(testTargets.apps)) {
    if (name === "radarr") continue;
    store.applications.push({
      fields: [
        { name: "prowlarrUrl", value: testTargets.prowlarrUrl },
        { name: "baseUrl", value: config.url },
        { name: "apiKey", privacy: "apiKey", value: "********" },
      ],
      id: store.applications.length + 1,
      implementation: name.charAt(0).toUpperCase() + name.slice(1),
      name: name.charAt(0).toUpperCase() + name.slice(1),
      syncLevel: "fullSync",
    });
  }

  const fake = new FakeClient(store);
  const { failStatus = false, syncStatuses } = options;
  let statusIndex = 0;

  return {
    fake,
    async req(method: string, requestPath: string, payload?: unknown) {
      const clean = requestPath.split("?", 1)[0] ?? requestPath;

      if (failStatus && clean === "system/status") {
        throw new Error("connect ECONNREFUSED prowlarr");
      }

      if (clean === "command/42" && syncStatuses !== undefined) {
        const status =
          syncStatuses[Math.min(statusIndex, syncStatuses.length - 1)];

        statusIndex += 1;
        return { id: 42, name: "ApplicationIndexerSync", status };
      }

      return clean === "command" && method === "POST"
        ? { id: 42, name: "ApplicationIndexerSync", status: "queued" }
        : await fake.req(method, requestPath, payload);
    },
  };
};

const makeConvergedLidarr = () => {
  const base = lidarrStore();

  return new FakeClient(
    {
      ...base,
      downloadclient: [
        {
          enable: true,
          fields: [
            { name: "host", value: testTargets.qbittorrent.host },
            { name: "port", value: testTargets.qbittorrent.port },
            { name: "useSsl", value: testTargets.qbittorrent.useSsl },
            { name: "urlBase", value: testTargets.qbittorrent.urlBase },
            { name: "musicCategory", value: "music" },
          ],
          id: 1,
          implementation: "QBittorrent",
        },
      ],
      "system/status": [{ version: "3.1.6" }],
    },
    {
      "config/mediamanagement": {
        id: 1,
        ...testTargets.apps["lidarr"]!.mediaManagement,
      },
      "config/naming": { id: 1, ...testTargets.apps["lidarr"]!.naming },
      "qualityprofile/schema": lidarrQualitySchema(),
    },
  );
};

test("reconcileAll isolates Readarr down, Prowlarr down, and mid-run app API errors", async (t) => {
  const work = mkdtempSync(path.join(os.tmpdir(), "arr-reconcile-iso-"));
  t.after(() => rmSync(work, { force: true, recursive: true }));

  // 1. Readarr down -> healthy apps and Prowlarr still reconcile; sync still runs cleanly.
  const prowlarr1 = makeHealthyProwlarr();
  const syncPath1 = path.join(work, "sync1.json");

  const summary1 = await captureLogs(() =>
    reconcileAll({
      appEntries: [
        {
          client: makeSimpleAppClient("radarr"),
          config: testTargets.apps["radarr"]!,
          name: "radarr",
        },
        {
          client: makeSimpleAppClient("sonarr"),
          config: testTargets.apps["sonarr"]!,
          name: "sonarr",
        },
        {
          client: makeConvergedLidarr(),
          config: testTargets.apps["lidarr"]!,
          name: "lidarr",
        },
        {
          client: makeSimpleAppClient("readarr", { failStatus: true }),
          config: testTargets.apps["readarr"]!,
          name: "readarr",
        },
      ],
      isPreview: false,
      keys,
      prowlarr: prowlarr1,
      prowlarrKey: keys["prowlarr"]!,
      readyAuthGraceSec: 0,
      readyTimeoutSec: 0.05,
      syncPath: syncPath1,
      targets: testTargets,
    }),
  );

  assert.deepEqual([...summary1.result.failed], ["readarr"]);
  assert.ok(summary1.result.prowlarrChanges > 0);
  assert.equal(JSON.parse(readFileSync(syncPath1, "utf8")).id, 42);
  assert.ok(
    prowlarr1.fake.writes.every(
      (w) => !(w.method === "DELETE" && w.path.startsWith("applications/")),
    ),
  );

  // 2. Prowlarr down -> *arr apps still reconcile; Prowlarr & sync trigger skipped.
  const prowlarr2 = makeHealthyProwlarr({ failStatus: true });
  const syncPath2 = path.join(work, "sync2.json");

  const summary2 = await captureLogs(() =>
    reconcileAll({
      appEntries: [
        {
          client: makeSimpleAppClient("radarr"),
          config: testTargets.apps["radarr"]!,
          name: "radarr",
        },
        {
          client: makeSimpleAppClient("sonarr"),
          config: testTargets.apps["sonarr"]!,
          name: "sonarr",
        },
      ],
      isPreview: false,
      keys,
      prowlarr: prowlarr2,
      prowlarrKey: keys["prowlarr"]!,
      readyAuthGraceSec: 0,
      readyTimeoutSec: 0.05,
      syncPath: syncPath2,
      targets: testTargets,
    }),
  );

  assert.deepEqual([...summary2.result.failed], ["prowlarr"]);
  assert.equal(summary2.result.prowlarrChanges, 0);
  assert.equal(prowlarr2.fake.writes.length, 0);

  // 3. Mid-run API failure on sonarr does not abort radarr or prowlarr.
  const prowlarr3 = makeHealthyProwlarr();

  const summary3 = await captureLogs(() =>
    reconcileAll({
      appEntries: [
        {
          client: makeSimpleAppClient("radarr"),
          config: testTargets.apps["radarr"]!,
          name: "radarr",
        },
        {
          client: makeSimpleAppClient("sonarr", {
            failOn: "config/mediamanagement",
          }),
          config: testTargets.apps["sonarr"]!,
          name: "sonarr",
        },
      ],
      isPreview: false,
      keys,
      prowlarr: prowlarr3,
      prowlarrKey: keys["prowlarr"]!,
      readyAuthGraceSec: 0,
      readyTimeoutSec: 0.05,
      targets: testTargets,
    }),
  );

  assert.deepEqual([...summary3.result.failed], ["sonarr"]);
  assert.ok(prowlarr3.fake.writes.length > 0);
});

test("verifySync tracks delayed completion, failure, timeout, stale downstream, and restart recovery", async (t) => {
  const work = mkdtempSync(path.join(os.tmpdir(), "arr-sync-verify-"));
  t.after(() => rmSync(work, { force: true, recursive: true }));
  const syncPath = path.join(work, "sync.json");

  await verifySync(
    syncPath,
    makeHealthyProwlarr(),
    [],
    testTargets.prowlarrDomain,
    {
      maxAttempts: 2,
      pollIntervalMs: 1,
    },
  );

  writeFileSync(syncPath, JSON.stringify({ id: "bad" }));
  await assert.rejects(
    verifySync(syncPath, makeHealthyProwlarr(), [], testTargets.prowlarrDomain),
    /invalid sync identity/,
  );

  // Delayed completion + restart recovery from existing sync.json (no POST command).
  writeFileSync(syncPath, JSON.stringify({ id: 42 }));

  const delayed = makeHealthyProwlarr({
    syncStatuses: ["queued", "started", "completed"],
  });

  await verifySync(
    syncPath,
    delayed,
    [{ client: makeSimpleAppClient("radarr"), name: "radarr" }],
    testTargets.prowlarrDomain,
    { maxAttempts: 5, pollIntervalMs: 1 },
  );

  assert.ok(delayed.fake.writes.every((w) => w.method !== "POST"));

  await assert.rejects(
    verifySync(
      syncPath,
      makeHealthyProwlarr({ syncStatuses: ["failed"] }),
      [{ client: makeSimpleAppClient("radarr"), name: "radarr" }],
      testTargets.prowlarrDomain,
      { maxAttempts: 2, pollIntervalMs: 1 },
    ),
    /sync failed or aborted/,
  );

  await assert.rejects(
    verifySync(
      syncPath,
      makeHealthyProwlarr({ syncStatuses: ["started", "started"] }),
      [{ client: makeSimpleAppClient("radarr"), name: "radarr" }],
      testTargets.prowlarrDomain,
      { maxAttempts: 2, pollIntervalMs: 1 },
    ),
    /sync timed out/,
  );

  await assert.rejects(
    verifySync(
      syncPath,
      makeHealthyProwlarr({ syncStatuses: ["completed"] }),
      [
        {
          client: makeSimpleAppClient("sonarr", { stale: true }),
          name: "sonarr",
        },
      ],
      testTargets.prowlarrDomain,
      { maxAttempts: 2, pollIntervalMs: 1 },
    ),
    /stale downstream: sonarr/,
  );
});

test("reconcileAll waits for Lidarr cold-boot metadata profile seeding and isolates timeouts", async () => {
  const base = makeConvergedLidarr();
  const seeded = lidarrStore().metadataprofile;
  const responses: unknown[] = [[], [{ id: 1, name: "None" }], seeded];
  let profileCalls = 0;

  const coldBootLidarr: Client = {
    async req(method, requestPath, payload) {
      const clean = requestPath.split("?", 1)[0] ?? requestPath;

      if (clean === "metadataprofile" && method === "GET") {
        const index = Math.min(profileCalls, responses.length - 1);

        profileCalls += 1;
        return responses[index];
      }

      return await base.req(method, requestPath, payload);
    },
  };

  const converged = await captureLogs(() =>
    reconcileAll({
      appEntries: [
        {
          client: coldBootLidarr,
          config: testTargets.apps["lidarr"]!,
          name: "lidarr",
        },
      ],
      isPreview: false,
      keys,
      prowlarr: makeHealthyProwlarr(),
      prowlarrKey: keys["prowlarr"]!,
      readyAuthGraceSec: 0,
      readyPollIntervalMs: 5,
      readyTimeoutSec: 1,
      targets: testTargets,
    }),
  );

  assert.equal(converged.result.failed.size, 0);
  assert.ok(profileCalls >= 3);

  const neverSeeded: Client = {
    async req(method, requestPath, payload) {
      const clean = requestPath.split("?", 1)[0] ?? requestPath;

      return clean === "metadataprofile" && method === "GET"
        ? [{ id: 1, name: "None" }]
        : await base.req(method, requestPath, payload);
    },
  };

  const timedOut = await captureLogs(() =>
    reconcileAll({
      appEntries: [
        {
          client: neverSeeded,
          config: testTargets.apps["lidarr"]!,
          name: "lidarr",
        },
      ],
      isPreview: false,
      keys,
      prowlarr: makeHealthyProwlarr(),
      prowlarrKey: keys["prowlarr"]!,
      readyAuthGraceSec: 0,
      readyPollIntervalMs: 5,
      readyTimeoutSec: 0.03,
      targets: testTargets,
    }),
  );

  assert.deepEqual([...timedOut.result.failed], ["lidarr"]);
});

test("removedProwlarrApps prunes only canonical managed registrations and rejects overlap", async () => {
  assert.throws(
    () =>
      parseTargets({
        ...testTargets,
        removedProwlarrApps: ["Radarr"],
      }),
    /also declared in apps/,
  );

  const remainingApps = Object.fromEntries(
    Object.entries(testTargets.apps).filter(([name]) => name !== "readarr"),
  );

  const targets = {
    ...testTargets,
    apps: remainingApps,
    removedProwlarrApps: ["readarr"],
  };

  const data = prowlarrStore();
  data.applications.push(
    {
      fields: [
        { name: "prowlarrUrl", value: testTargets.prowlarrUrl },
        { name: "baseUrl", value: "http://127.0.0.1:24787" },
        { name: "apiKey", privacy: "apiKey", value: "********" },
      ],
      id: 41,
      implementation: "Readarr",
      name: "Readarr",
      syncLevel: "fullSync",
    },
    {
      fields: [
        { name: "prowlarrUrl", value: testTargets.prowlarrUrl },
        { name: "baseUrl", value: "http://127.0.0.1:24787" },
        { name: "apiKey", privacy: "apiKey", value: "********" },
      ],
      id: 42,
      implementation: "Readarr",
      name: "Readarr (custom)",
      syncLevel: "fullSync",
    },
    {
      fields: [
        { name: "prowlarrUrl", value: "https://other.example" },
        { name: "baseUrl", value: "http://127.0.0.1:24787" },
        { name: "apiKey", privacy: "apiKey", value: "********" },
      ],
      id: 43,
      implementation: "Readarr",
      name: "Readarr",
      syncLevel: "fullSync",
    },
  );

  const client = new FakeClient(data);
  await captureLogs(() => reconcileProwlarr(client, targets, keys));

  const deleted = client.writes.filter(
    (write) =>
      write.method === "DELETE" && write.path.startsWith("applications/"),
  );

  assert.deepEqual(
    deleted.map((write) => write.path),
    ["applications/41"],
  );

  const remainingIds = new Set(
    (client.store.get("applications") ?? []).map((app) => app["id"]),
  );

  assert.equal(remainingIds.has(41), false);
  assert.equal(remainingIds.has(42), true);
  assert.equal(remainingIds.has(43), true);
});
