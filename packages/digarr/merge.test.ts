// Loopback HTTP fixtures mirror the host's local-ingress topology.
/* eslint-disable sonarjs/no-clear-text-protocols */

// Unit and seeded property tests for digarr-reconcile pure logic.
//
// Evidence label: type-checked (tsc --noEmit at build), example-tested and
// seeded-property-tested here (node --test at check), wrapper-link-checked at
// installCheck, and integration-tested against real Digarr + PostgreSQL 18 in
// modules/arr/digarr-test.nix (digarr-vm). Not formally verified.

import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";

import { readCredential } from "../ts-lib/credentials.ts";
import { isRecord } from "../ts-lib/guards.ts";
import {
  type DesiredTarget,
  diffSettings,
  diffTarget,
  findJellyfinMusicLibraryId,
  findJellyfinUserId,
  findMatchingTarget,
  MASKED_SECRET,
  parseTargets,
  type TargetRow,
} from "./merge.ts";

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

const sampleTargets = {
  ai: {
    baseUrl: "http://127.0.0.1:11436/v1/",
    model: "qwen3.5-9b",
    provider: "openai-compatible",
  },
  allowedOrigin: "https://digarr.aset.love/",
  baseUrl: "http://127.0.0.1:24086/",
  jellyfin: {
    apiKeyCredential: "jellyfin_api_key",
    libraryName: "Music",
    url: "http://127.0.0.1:24096/",
    username: "yi",
  },
  lidarr: {
    apiKeyCredential: "lidarr_api_key",
    publicUrl: "https://lidarr.aset.love",
    url: "http://127.0.0.1:24686/",
  },
  proxyUser: "yi",
  slskd: {
    apiKeyCredential: "slskd_api_key",
    lidarrDownloadPath: "/persist/media/downloads/soulseek",
    url: "http://127.0.0.1:24530/",
  },
};

test("parseTargets normalizes trailing slashes and fails closed on invalid input", () => {
  const parsed = parseTargets(sampleTargets);
  assert.equal(parsed.baseUrl, "http://127.0.0.1:24086");
  assert.equal(parsed.allowedOrigin, "https://digarr.aset.love");
  assert.equal(parsed.lidarr?.url, "http://127.0.0.1:24686");
  assert.equal(parsed.ai?.baseUrl, "http://127.0.0.1:11436/v1");
  assert.equal(parsed.jellyfin?.url, "http://127.0.0.1:24096");
  assert.equal(parsed.slskd?.url, "http://127.0.0.1:24530");

  assert.throws(() => parseTargets(null), /invalid digarr reconcile targets/);
  assert.throws(
    () => parseTargets({ ...sampleTargets, baseUrl: "" }),
    /baseUrl/,
  );
  assert.throws(
    () => parseTargets({ ...sampleTargets, lidarr: { url: "http://x" } }),
    /lidarr.*apiKeyCredential/s,
  );
  assert.throws(
    () => parseTargets({ ...sampleTargets, ai: "bad" }),
    /\["ai"\]/,
  );
});

test("readCredential strips one trailing newline pair and rejects empty or multi-line secrets", (context) => {
  const directory = mkdtempSync(path.join(os.tmpdir(), "digarr-cred-"));
  context.after(() => {
    rmSync(directory, { force: true, recursive: true });
  });

  writeFileSync(path.join(directory, "plain"), "secret-key");
  writeFileSync(path.join(directory, "lf"), "secret-key\n");
  writeFileSync(path.join(directory, "crlf"), "secret-key\r\n");
  writeFileSync(path.join(directory, "empty"), "\n");
  writeFileSync(path.join(directory, "multiline"), "line-1\nline-2\n");

  assert.equal(readCredential(directory, "plain"), "secret-key");
  assert.equal(readCredential(directory, "lf"), "secret-key");
  assert.equal(readCredential(directory, "crlf"), "secret-key");
  assert.throws(
    () => readCredential(directory, "empty"),
    /invalid single-line credential/,
  );
  assert.throws(
    () => readCredential(directory, "multiline"),
    /invalid single-line credential/,
  );
});

test("Jellyfin user and music library resolution prefers exact name match and fails closed on absence", () => {
  const users = [
    { Id: "u-other", Name: "Guest" },
    { Id: "u-yi", Name: "Yi" },
  ];

  assert.equal(findJellyfinUserId(users, "yi"), "u-yi");
  assert.equal(findJellyfinUserId(users, "missing"), undefined);

  // When multiple music libraries exist, libraryName selects the exact match.
  const multiMusic = {
    Items: [
      { CollectionType: "movies", Id: "lib-mov", Name: "Music" },
      { CollectionType: "music", Id: "lib-audio", Name: "Audiobooks" },
      { CollectionType: "music", Id: "lib-music", Name: "Music" },
    ],
  };

  assert.equal(findJellyfinMusicLibraryId(multiMusic, "music"), "lib-music");

  // Several music libraries without a name match are ambiguous.
  assert.equal(
    findJellyfinMusicLibraryId(
      {
        Items: [
          { CollectionType: "music", Id: "lib-a", Name: "Audio" },
          { CollectionType: "music", Id: "lib-b", Name: "Concerts" },
        ],
      },
      "Music",
    ),
    undefined,
  );

  // Single renamed music library still resolves by CollectionType.
  assert.equal(
    findJellyfinMusicLibraryId(
      {
        Items: [
          { CollectionType: "movies", Id: "lib-mov", Name: "Movies" },
          { CollectionType: "music", Id: "lib-mus", Name: "Audio" },
        ],
      },
      "Music",
    ),
    "lib-mus",
  );
  // Untyped view matching libraryName resolves; non-music libraries never do.
  assert.equal(
    findJellyfinMusicLibraryId(
      { Items: [{ Id: "lib-name", Name: "Music" }] },
      "music",
    ),
    "lib-name",
  );
  assert.equal(
    findJellyfinMusicLibraryId(
      { Items: [{ CollectionType: "movies", Id: "lib-mov", Name: "Music" }] },
      "Music",
    ),
    undefined,
  );
  assert.equal(findJellyfinMusicLibraryId({ Items: [] }, "Music"), undefined);
});

const buildRandomSettingsCase = (
  random: () => number,
  index: number,
): {
  current: Record<string, unknown>;
  desired: Record<string, unknown>;
  desiredPreferences: Record<string, unknown>;
  secrets: Record<string, string>;
} => {
  const scalarKeys = [
    "aiModel",
    "aiProvider",
    "jellyfinUserId",
    "lidarrUrl",
  ] as const;

  const preferencesRoll = random();

  const current: Record<string, unknown> = {
    ...(preferencesRoll < 0.7 && {
      preferences:
        preferencesRoll < 0.55 ? { keep: `pref-${index}` } : "corrupt",
    }),
    unmanaged: `u-${index}`,
  };

  const desired: Record<string, unknown> = {};
  const desiredPreferences: Record<string, unknown> = {};
  const secrets: Record<string, string> = {};

  for (const key of scalarKeys) {
    current[key] = random() < 0.5 ? `v-${Math.floor(random() * 3)}` : "";
    if (random() < 0.7) desired[key] = `v-${Math.floor(random() * 3)}`;
  }

  if (random() < 0.6) {
    desiredPreferences["lidarrPublicUrl"] =
      `https://lidarr-${index % 2}.example`;
  }

  if (random() < 0.7) {
    current["lidarrApiKey"] = random() < 0.5 ? MASKED_SECRET : "";
    secrets["lidarrApiKey"] = `secret-${index}`;
  }

  return { current, desired, desiredPreferences, secrets };
};

const applySettingsPatch = (
  current: Record<string, unknown>,
  patch: Record<string, unknown>,
  secrets: Record<string, string>,
): Record<string, unknown> => {
  const existingPreferences = isRecord(current["preferences"])
    ? current["preferences"]
    : {};

  const patchPreferences = isRecord(patch["preferences"])
    ? patch["preferences"]
    : undefined;

  const applied: Record<string, unknown> = {
    ...current,
    ...patch,
    ...(patchPreferences !== undefined && {
      preferences: { ...existingPreferences, ...patchPreferences },
    }),
  };

  for (const secretKey of Object.keys(secrets)) {
    applied[secretKey] = MASKED_SECRET;
  }

  return applied;
};

test("property: diffSettings is idempotent across missing/corrupt preferences and empty inputs", () => {
  const random = mulberry32(0x20_26_12_27);

  assert.deepEqual(diffSettings({}, {}, {}, {}), { drifted: false, patch: {} });

  for (let index = 0; index < 200; index += 1) {
    const { current, desired, desiredPreferences, secrets } =
      buildRandomSettingsCase(random, index);

    const first = diffSettings(current, desired, secrets, desiredPreferences);
    const applied = applySettingsPatch(current, first.patch, secrets);

    assert.equal(applied["unmanaged"], `u-${index}`);

    if (isRecord(current["preferences"])) {
      assert.equal(
        (applied["preferences"] as Record<string, unknown>)["keep"],
        `pref-${index}`,
      );
    }

    const second = diffSettings(applied, desired, secrets, desiredPreferences);
    assert.equal(second.drifted, false);
    assert.deepEqual(second.patch, secrets);
  }
});

const buildDesiredTarget = (
  random: () => number,
  index: number,
): DesiredTarget => {
  const kind = index % 3;

  if (kind === 0) {
    return {
      config: { useServerConnection: true },
      name: "Lidarr",
      secretKeys: [],
      type: "lidarr",
    };
  }

  if (kind === 1) {
    return {
      config: {
        apiKey: `slskd-key-${index}`,
        lidarrDownloadPath: "/persist/media/downloads/soulseek",
        lidarrTargetId: 1,
        url: "http://127.0.0.1:24530",
      },
      name: "Soulseek (slskd)",
      secretKeys: ["apiKey"],
      type: "slskd",
    };
  }

  return {
    config: {
      apiKey: `jf-key-${index}`,
      url: "http://127.0.0.1:24096",
      userId: random() < 0.5 ? "yi-guid-1" : "yi-guid-2",
    },
    name: "Jellyfin",
    secretKeys: ["apiKey"],
    type: "jellyfin-playlist",
  };
};

const buildExistingTargets = (
  random: () => number,
  desired: DesiredTarget,
  index: number,
): { hasMatch: boolean; rows: TargetRow[] } => {
  // Always include a same-type UI-managed target with a different name so
  // diffTarget must never clobber it.
  const uiManaged: TargetRow = {
    config: { custom: `ui-${index}` },
    enabled: true,
    id: 99,
    name: `Custom UI ${desired.type}`,
    owned: true,
    type: desired.type,
    userId: 1,
  };

  if (random() >= 0.6) return { hasMatch: false, rows: [uiManaged] };

  const seededConfig: Record<string, unknown> = {
    extra: `keep-${index}`,
    ...(desired.type === "lidarr" && {
      useServerConnection: random() < 0.5,
    }),
    ...(desired.type === "slskd" && {
      apiKey: random() < 0.5 ? MASKED_SECRET : "",
      lidarrTargetId: random() < 0.5 ? 1 : 77,
      url: "http://127.0.0.1:24530",
    }),
    ...(desired.type === "jellyfin-playlist" && {
      apiKey: random() < 0.5 ? MASKED_SECRET : "",
      url: "http://127.0.0.1:24096",
      userId: "old-guid",
    }),
  };

  return {
    hasMatch: true,
    rows: [
      uiManaged,
      {
        config: seededConfig,
        enabled: random() < 0.5,
        id: 42,
        name: random() < 0.5 ? desired.name : desired.name.toLowerCase(),
        owned: true,
        type: desired.type,
        userId: 1,
      },
    ],
  };
};

test("property: diffTarget converges to drifted=false for lidarr, slskd, and jellyfin-playlist while preserving UI targets", () => {
  const random = mulberry32(0x12_27_20_26);

  for (let index = 0; index < 300; index += 1) {
    const desired = buildDesiredTarget(random, index);
    const { hasMatch, rows } = buildExistingTargets(random, desired, index);
    const first = diffTarget(rows, desired, 1);

    if (hasMatch) {
      assert.equal(first.existingId, 42);
    } else {
      assert.equal(first.action, "create");
      assert.equal(first.drifted, true);
    }

    const patchConfig = first.payload?.["config"] as
      Record<string, unknown> | undefined;

    const matched = rows.find((row) => row.id === 42);

    const storedConfig: Record<string, unknown> =
      hasMatch && matched !== undefined
        ? { ...matched.config, ...patchConfig }
        : { ...desired.config };

    for (const secretKey of desired.secretKeys) {
      storedConfig[secretKey] = MASKED_SECRET;
    }

    if (hasMatch) {
      assert.equal(storedConfig["extra"], `keep-${index}`);
    }

    const convergedRows: TargetRow[] = [
      rows[0] as TargetRow,
      {
        config: storedConfig,
        enabled: true,
        id: 42,
        name: desired.name,
        owned: true,
        type: desired.type,
        userId: 1,
      },
    ];

    const second = diffTarget(convergedRows, desired, 1);
    assert.equal(second.drifted, false);
    assert.equal(second.existingId, 42);

    if (desired.secretKeys.length === 0) {
      assert.equal(second.action, "noop");
      assert.equal(second.payload, undefined);
    } else {
      assert.equal(second.action, "update");

      const expectedSecrets = Object.fromEntries(
        desired.secretKeys.map((key) => [key, desired.config[key]]),
      );

      assert.deepEqual(second.payload, { config: expectedSecrets });
    }
  }
});

test("property: findMatchingTarget requires ownership and exact name match (never clobbering UI targets)", () => {
  const random = mulberry32(0x42_20_26_12);

  for (let index = 0; index < 200; index += 1) {
    const foreign: TargetRow = {
      config: {},
      enabled: true,
      id: 1,
      name: "Lidarr",
      owned: false,
      type: "lidarr",
      userId: 99,
    };

    const explicitNotOwnedSameUser: TargetRow = {
      config: {},
      enabled: true,
      id: 4,
      name: "Lidarr",
      owned: false,
      type: "lidarr",
      userId: 1,
    };

    const otherOwned: TargetRow = {
      config: {},
      enabled: true,
      id: 2,
      name: `Custom-${index}`,
      owned: true,
      type: "lidarr",
      userId: 1,
    };

    const exactOwned: TargetRow = {
      config: {},
      enabled: true,
      id: 3,
      name: "lidarr",
      owned: true,
      type: "lidarr",
      userId: 1,
    };

    const unflaggedByUser: TargetRow = {
      config: {},
      enabled: true,
      id: 5,
      name: "Lidarr",
      type: "lidarr",
      userId: 1,
    };

    assert.equal(
      findMatchingTarget([foreign], "lidarr", "Lidarr", 1),
      undefined,
    );
    assert.equal(
      findMatchingTarget([explicitNotOwnedSameUser], "lidarr", "Lidarr", 1),
      undefined,
    );
    assert.equal(
      findMatchingTarget([foreign, otherOwned], "lidarr", "Lidarr", 1),
      undefined,
    );
    assert.equal(
      findMatchingTarget([unflaggedByUser], "lidarr", "Lidarr"),
      undefined,
    );
    assert.equal(
      findMatchingTarget([unflaggedByUser], "lidarr", "Lidarr", 1)?.id,
      5,
    );

    const rows =
      random() < 0.5
        ? [foreign, explicitNotOwnedSameUser, otherOwned, exactOwned]
        : [exactOwned, foreign, otherOwned, explicitNotOwnedSameUser];

    assert.equal(findMatchingTarget(rows, "lidarr", "Lidarr", 1)?.id, 3);
  }
});
