// Unit and invariant tests for arr-reconcile.ts against evaluated targets:
// duplicate-app pruning, proxy/indexer/Torrent-Indexer BR convergence, write
// ordering, masked-field drift, and the lidarr app reconcile with URL
// normalization warnings.

import assert from "node:assert/strict";
import { test } from "node:test";

import { reconcileApp } from "./app.ts";
import { getField, prowlarrHosts } from "./fields.ts";
import { isRecord } from "./guards.ts";
import { reconcileProwlarr } from "./prowlarr.ts";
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
      name: testTargets.torrentIndexer.name,
    },
    {
      definitionName: "limetorrents",
      fields: [],
      id: 2,
      implementation: "Cardigann",
      name: "LimeTorrents",
    },
  ],
  "indexer/schema": [
    {
      appProfileId: 0,
      definitionName: "0daykie",
      enable: true,
      fields: [{ name: "definitionFile", value: "0daykie" }],
      implementation: "Cardigann",
    },
    {
      appProfileId: 0,
      definitionName: testTargets.torrentIndexer.definitionName,
      enable: true,
      fields: [
        {
          name: "definitionFile",
          value: testTargets.torrentIndexer.definitionName,
        },
        { name: "indexer", value: 5 },
      ],
      implementation: "Cardigann",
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
  metadataprofile: [{ id: 3, name: "Standard" }],
  qualityprofile: [{ id: 7, name: "All-in-One" }],
  rootFolder: [],
});

test("reconcileProwlarr converges duplicates, proxy, and Torrent-Indexer BR", async () => {
  const client = new FakeClient(prowlarrStore());
  const { result: changes } = await captureLogs(() =>
    reconcileProwlarr(client, testTargets, keys),
  );
  assert.ok(changes > 0);
  assert.deepEqual(client.store.get("indexerproxy")?.[0]?.["tags"], [9]);
  const ti = (client.store.get("indexer") ?? []).find(
    (indexer) => indexer["name"] === testTargets.torrentIndexer.name,
  );
  assert.ok(ti !== undefined);
  assert.equal(ti["appProfileId"], 1);
  assert.equal(ti["enable"], true);
  assert.equal(
    getField(ti, "definitionFile"),
    testTargets.torrentIndexer.definitionName,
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

test("reconcileProwlarr second run is idempotent", async () => {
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
});

test("reconcileApp normalizes indexers, pins clients, and counts mutations", async () => {
  const client = new FakeClient(lidarrStore());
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
  assert.equal(mutations, 3);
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
});
