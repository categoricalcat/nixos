// Unit and seeded property tests for Lidarr/Readarr v1 metadata and quality
// profile reconciliation: toggle-list updates, Readarr scalar fields, creation
// from template/schema, unmanaged profile preservation, idempotence, and
// fail-closed validation.

import assert from "node:assert/strict";
import { test } from "node:test";

import {
  applyLidarrMetadataTarget,
  applyQualityProfileTarget,
  reconcileMetadataProfiles,
  reconcileQualityProfiles,
} from "./profiles.ts";
import { FakeClient } from "./test-support.ts";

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

const makeLidarrMetadataStore = () => ({
  metadataprofile: [
    {
      id: 1,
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
        { albumType: { id: 6, name: "Live" }, allowed: false },
      ],
    },
    {
      id: 2,
      name: "None",
      primaryAlbumTypes: [],
      releaseStatuses: [],
      secondaryAlbumTypes: [],
    },
    {
      id: 3,
      name: "Custom UI Profile",
      primaryAlbumTypes: [
        { albumType: { id: 0, name: "Album" }, allowed: true },
      ],
      releaseStatuses: [
        { allowed: true, releaseStatus: { id: 0, name: "Official" } },
      ],
      secondaryAlbumTypes: [
        { albumType: { id: 0, name: "Studio" }, allowed: true },
      ],
    },
  ],
});

const makeQualitySchema = () => ({
  cutoff: 0,
  cutoffFormatScore: 0,
  formatItems: [],
  items: [
    { allowed: false, items: [], quality: { id: 2, name: "MP3-VBR-V0" } },
    { allowed: false, items: [], quality: { id: 4, name: "MP3-320" } },
    { allowed: false, items: [], quality: { id: 6, name: "FLAC" } },
    { allowed: false, items: [], quality: { id: 21, name: "FLAC 24bit" } },
  ],
  minFormatScore: 0,
  name: "",
  upgradeAllowed: false,
});

test("reconcileMetadataProfiles updates Lidarr Standard toggles, creates missing from template, preserves UI profiles, and rejects unknown names", async () => {
  const client = new FakeClient(makeLidarrMetadataStore());

  const customBefore = structuredClone(
    client.store.get("metadataprofile")?.[2],
  );

  const desired = [
    {
      name: "Standard",
      primaryAlbumTypes: ["Album", "EP"],
      releaseStatuses: ["Official"],
      secondaryAlbumTypes: ["Studio", "Compilation", "Live"],
    },
    {
      name: "Singles Only",
      primaryAlbumTypes: ["Single"],
      releaseStatuses: ["Official", "Bootleg"],
      secondaryAlbumTypes: ["Studio"],
    },
  ];

  const first = await reconcileMetadataProfiles(client, "lidarr", desired);
  assert.equal(first, 2);
  assert.deepEqual(
    client.writes.map((write) => write.method),
    ["PUT", "POST"],
  );

  const profiles = client.store.get("metadataprofile") ?? [];
  const updated = profiles.find((entry) => entry["name"] === "Standard");
  const created = profiles.find((entry) => entry["name"] === "Singles Only");

  const customAfter = profiles.find(
    (entry) => entry["name"] === "Custom UI Profile",
  );

  assert.ok(updated !== undefined && created !== undefined);
  assert.deepEqual(customAfter, customBefore);
  assert.deepEqual(
    (updated["primaryAlbumTypes"] as { allowed: boolean }[]).map(
      (entry) => entry.allowed,
    ),
    [true, true, false],
  );
  assert.deepEqual(
    (created["primaryAlbumTypes"] as { allowed: boolean }[]).map(
      (entry) => entry.allowed,
    ),
    [false, false, true],
  );

  client.writes.length = 0;
  assert.equal(await reconcileMetadataProfiles(client, "lidarr", desired), 0);
  assert.equal(client.writes.length, 0);

  await assert.rejects(
    reconcileMetadataProfiles(client, "lidarr", [
      {
        name: "Standard",
        primaryAlbumTypes: ["Album", "BogusType"],
        releaseStatuses: ["Official"],
        secondaryAlbumTypes: ["Studio"],
      },
    ]),
    /unknown primaryAlbumTypes 'BogusType'/,
  );

  await assert.rejects(
    reconcileMetadataProfiles(client, "lidarr", [
      {
        name: "Standard",
        primaryAlbumTypes: ["Album"],
        releaseStatuses: ["BogusStatus"],
        secondaryAlbumTypes: ["Studio"],
      },
    ]),
    /unknown releaseStatuses 'BogusStatus'/,
  );

  await assert.rejects(
    reconcileMetadataProfiles(client, "lidarr", [
      {
        name: "Standard",
        primaryAlbumTypes: ["Album"],
        releaseStatuses: ["Official"],
        secondaryAlbumTypes: ["BogusSecondary"],
      },
    ]),
    /unknown secondaryAlbumTypes 'BogusSecondary'/,
  );

  await assert.rejects(
    reconcileMetadataProfiles(client, "lidarr", [
      {
        name: "None",
        primaryAlbumTypes: ["Album"],
        releaseStatuses: ["Official"],
        secondaryAlbumTypes: ["Studio"],
      },
    ]),
    /refusing to modify built-in None profile/,
  );

  const onlyNone = new FakeClient({
    metadataprofile: [
      {
        id: 2,
        name: "None",
        primaryAlbumTypes: [],
        releaseStatuses: [],
        secondaryAlbumTypes: [],
      },
    ],
  });

  await assert.rejects(
    reconcileMetadataProfiles(onlyNone, "lidarr", [
      {
        name: "Standard",
        primaryAlbumTypes: ["Album"],
        releaseStatuses: ["Official"],
        secondaryAlbumTypes: ["Studio"],
      },
    ]),
    /no template metadataprofile available/,
  );
});

test("reconcileMetadataProfiles updates and creates Readarr profiles idempotently while preserving unmanaged ones", async () => {
  const unmanaged = {
    allowedLanguages: "fra",
    id: 2,
    ignored: ["sample"],
    minPages: 50,
    minPopularity: 5,
    name: "French UI",
  };

  const client = new FakeClient({
    metadataprofile: [
      {
        allowedLanguages: "eng, null",
        id: 1,
        ignored: [],
        minPages: 0,
        minPopularity: 350,
        name: "Standard",
        skipMissingDate: true,
        skipMissingIsbn: false,
        skipPartsAndSets: true,
        skipSeriesSecondary: false,
      },
      unmanaged,
    ],
  });

  const desired = [
    {
      allowedLanguages: "eng, por, null",
      ignored: [],
      minPages: 0,
      minPopularity: 10,
      name: "Standard",
      skipMissingDate: true,
      skipMissingIsbn: false,
      skipPartsAndSets: true,
      skipSeriesSecondary: false,
    },
    {
      allowedLanguages: "por",
      minPopularity: 0,
      name: "Portuguese",
    },
  ];

  assert.equal(await reconcileMetadataProfiles(client, "readarr", desired), 2);
  const stored = client.store.get("metadataprofile") ?? [];
  assert.equal(stored[0]?.["allowedLanguages"], "eng, por, null");
  assert.equal(stored[0]?.["minPopularity"], 10);
  assert.deepEqual(stored[1], unmanaged);
  assert.equal(stored[2]?.["name"], "Portuguese");
  assert.equal(stored[2]?.["allowedLanguages"], "por");

  client.writes.length = 0;
  assert.equal(await reconcileMetadataProfiles(client, "readarr", desired), 0);
  assert.equal(client.writes.length, 0);
});

test("reconcileQualityProfiles creates from schema, updates grouped profiles, preserves UI profiles, and fails closed", async () => {
  const uiProfile = {
    cutoff: 4,
    cutoffFormatScore: 0,
    formatItems: [],
    id: 9,
    items: [{ allowed: true, items: [], quality: { id: 4, name: "MP3-320" } }],
    minFormatScore: 0,
    name: "UI Portable",
    upgradeAllowed: false,
  };

  const client = new FakeClient(
    {
      qualityprofile: [
        {
          cutoff: 1001,
          cutoffFormatScore: 0,
          formatItems: [],
          id: 2,
          items: [
            {
              allowed: false,
              id: 1000,
              items: [
                {
                  allowed: false,
                  items: [],
                  quality: { id: 4, name: "MP3-320" },
                },
              ],
              name: "High Quality Lossy",
            },
            {
              allowed: true,
              id: 1001,
              items: [
                { allowed: true, items: [], quality: { id: 6, name: "FLAC" } },
                {
                  allowed: true,
                  items: [],
                  quality: { id: 21, name: "FLAC 24bit" },
                },
              ],
              name: "Lossless",
            },
          ],
          minFormatScore: 0,
          name: "Lossless",
          upgradeAllowed: false,
        },
        uiProfile,
      ],
    },
    { "qualityprofile/schema": makeQualitySchema() },
  );

  const targets = [
    {
      allowed: ["FLAC 24bit", "FLAC", "MP3-320", "MP3-VBR-V0"],
      cutoff: "FLAC",
      name: "All-in-One",
      upgradeAllowed: true,
    },
    {
      allowed: ["FLAC", "MP3-320"],
      cutoff: "FLAC",
      name: "Lossless",
      upgradeAllowed: true,
    },
  ];

  assert.equal(await reconcileQualityProfiles(client, "lidarr", targets), 2);
  const profiles = client.store.get("qualityprofile") ?? [];
  const created = profiles.find((entry) => entry["name"] === "All-in-One");
  assert.ok(created !== undefined);
  assert.equal(created["cutoff"], 6);
  assert.equal(created["upgradeAllowed"], true);

  const grouped = profiles.find((entry) => entry["name"] === "Lossless");
  assert.ok(grouped !== undefined);
  assert.equal(grouped["cutoff"], 1001);
  assert.equal(grouped["upgradeAllowed"], true);
  assert.deepEqual(
    profiles.find((entry) => entry["name"] === "UI Portable"),
    uiProfile,
  );

  client.writes.length = 0;
  assert.equal(await reconcileQualityProfiles(client, "lidarr", targets), 0);
  assert.equal(client.writes.length, 0);

  await assert.rejects(
    reconcileQualityProfiles(client, "lidarr", [
      {
        allowed: ["MP3-320"],
        cutoff: "FLAC",
        name: "All-in-One",
        upgradeAllowed: true,
      },
    ]),
    /cutoff 'FLAC' must be included in allowed qualities/,
  );

  await assert.rejects(
    reconcileQualityProfiles(client, "lidarr", [
      {
        allowed: ["MP3-320"],
        cutoff: "BogusCutoff",
        name: "All-in-One",
        upgradeAllowed: true,
      },
    ]),
    /unknown cutoff 'BogusCutoff'/,
  );

  await assert.rejects(
    reconcileQualityProfiles(client, "lidarr", [
      {
        allowed: ["BogusQuality"],
        cutoff: "BogusQuality",
        name: "All-in-One",
        upgradeAllowed: true,
      },
    ]),
    /unknown quality 'BogusQuality'/,
  );
});

const pickSubset = (
  random: () => number,
  pool: readonly string[],
): string[] => {
  const chosen = pool.filter(() => random() < 0.5);
  return chosen.length > 0 ? chosen : [pool[0] ?? ""];
};

test("property: applyLidarrMetadataTarget is idempotent and preserves unmanaged fields", () => {
  const random = mulberry32(0x20_26_12_27);
  const primaries = ["Album", "EP", "Single"];
  const secondaries = ["Studio", "Compilation", "Live"];
  const statuses = ["Official", "Bootleg"];

  for (let index = 0; index < 200; index += 1) {
    const base = {
      ...makeLidarrMetadataStore().metadataprofile[0],
      unmanaged: `meta-${index}`,
    };

    const target = {
      name: "Standard",
      primaryAlbumTypes: pickSubset(random, primaries),
      releaseStatuses: pickSubset(random, statuses),
      secondaryAlbumTypes: pickSubset(random, secondaries),
    };

    const once = applyLidarrMetadataTarget(base, target, "lidarr");
    const twice = applyLidarrMetadataTarget(once, target, "lidarr");
    assert.deepEqual(twice, once);
    assert.equal(once["unmanaged"], `meta-${index}`);
    assert.equal(once["id"], base.id);
  }
});

test("property: applyQualityProfileTarget is idempotent on flat and grouped profiles and preserves order", () => {
  const random = mulberry32(0x27_12_20_26);
  const flatPool = ["MP3-VBR-V0", "MP3-320", "FLAC", "FLAC 24bit"];

  for (let index = 0; index < 200; index += 1) {
    const isGrouped = random() < 0.5;

    const base = isGrouped
      ? {
          cutoff: 1000,
          cutoffFormatScore: 0,
          formatItems: [{ format: 1, score: 10 }],
          id: 7,
          items: [
            {
              allowed: random() < 0.5,
              id: 1000,
              items: [
                {
                  allowed: random() < 0.5,
                  items: [],
                  quality: { id: 2, name: "MP3-VBR-V0" },
                },
                {
                  allowed: random() < 0.5,
                  items: [],
                  quality: { id: 4, name: "MP3-320" },
                },
              ],
              name: "Lossy",
            },
            {
              allowed: random() < 0.5,
              id: 1001,
              items: [
                {
                  allowed: random() < 0.5,
                  items: [],
                  quality: { id: 6, name: "FLAC" },
                },
                {
                  allowed: random() < 0.5,
                  items: [],
                  quality: { id: 21, name: "FLAC 24bit" },
                },
              ],
              name: "Lossless",
            },
          ],
          minFormatScore: 5,
          name: "Existing",
          unmanaged: `qp-${index}`,
          upgradeAllowed: random() < 0.5,
        }
      : { ...makeQualitySchema(), id: 8, unmanaged: `qp-${index}` };

    const allowed = pickSubset(random, flatPool);

    const cutoff =
      allowed[Math.floor(random() * allowed.length)] ?? allowed[0] ?? "FLAC";

    const target = {
      allowed,
      cutoff,
      name: "All-in-One",
      upgradeAllowed: random() < 0.5,
    };

    const once = applyQualityProfileTarget(base, target, "lidarr");
    const twice = applyQualityProfileTarget(once, target, "lidarr");
    assert.deepEqual(twice, once);
    assert.equal(once["unmanaged"], `qp-${index}`);
    assert.equal((once["items"] as unknown[]).length, base.items.length);
  }
});
