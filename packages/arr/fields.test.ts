import assert from "node:assert/strict";
import { test } from "node:test";

import { stripTrailingSlashes } from "../ts-lib/strings.ts";
import {
  getField,
  normalizeProwlarrUrl,
  patchRecord,
  prowlarrHosts,
  rootFolderPayload,
  setFields,
  stripMasked,
} from "./fields.ts";
import { testTargets } from "./test-support.ts";

// Dependency-free seeded PRNG (same idiom as firecrawl-mcp/cache.test.ts).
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

const pick = <T>(items: readonly T[], random: () => number): T => {
  const item = items[Math.floor(random() * items.length)];
  assert.ok(item !== undefined);
  return item;
};

test("setFields patches existing fields and only inserts when asked", () => {
  assert.equal(
    getField(setFields({ fields: [] }, { missing: 1 }, false), "missing"),
    undefined,
  );
  assert.equal(
    getField(setFields({ fields: [] }, { missing: 1 }, true), "missing"),
    1,
  );
});

test("stripMasked removes apiKey values only", () => {
  assert.deepEqual(
    stripMasked({ fields: [{ name: "apiKey", value: "secret" }] }),
    { fields: [{ name: "apiKey" }] },
  );
});

test("prowlarr hosts accept the domain aliases and loopback listeners", () => {
  const hosts = prowlarrHosts(
    testTargets.prowlarrUrl,
    testTargets.prowlarrDomain,
  );

  assert.ok(hosts.has(testTargets.prowlarrDomain));
  assert.ok(hosts.has(`${testTargets.prowlarrDomain}:443`));
  assert.ok(hosts.has(`127.0.0.1:${new URL(testTargets.prowlarrUrl).port}`));
});

test("normalizeProwlarrUrl rewrites known hosts to the loopback listener", () => {
  const hosts = prowlarrHosts(
    testTargets.prowlarrUrl,
    testTargets.prowlarrDomain,
  );

  const u1 = normalizeProwlarrUrl(
    `https://${testTargets.prowlarrDomain}/4/`,
    testTargets.prowlarrUrl,
    hosts,
  );

  assert.equal(u1, `${testTargets.prowlarrUrl}/4/`);
  assert.equal(
    normalizeProwlarrUrl(
      ` HTTPS://${testTargets.prowlarrDomain}:443/4/ `,
      testTargets.prowlarrUrl,
      hosts,
    ),
    u1,
  );
  assert.equal(
    normalizeProwlarrUrl(u1 ?? "", testTargets.prowlarrUrl, hosts),
    u1,
  );
  assert.equal(normalizeProwlarrUrl("", testTargets.prowlarrUrl, hosts), null);
  assert.equal(
    normalizeProwlarrUrl(
      "https://other.example/1/",
      testTargets.prowlarrUrl,
      hosts,
    ),
    null,
  );
});

test("rootFolderPayload skips existing paths and maps profile ids", () => {
  assert.equal(
    rootFolderPayload(
      [{ path: "/persist/media/movies/" }],
      "/persist/media/movies",
      "radarr",
      "v3",
      [],
      [],
    ),
    null,
  );

  const payload = rootFolderPayload(
    [],
    "/persist/media/music",
    "lidarr",
    "v1",
    [{ id: 7, name: "All-in-One" }],
    [{ id: 3, name: "Standard" }],
  );

  assert.equal(payload?.["defaultQualityProfileId"], 7);
  assert.equal(payload?.["defaultMetadataProfileId"], 3);
  assert.equal(payload?.["name"], "Lidarr");
});

test("property: normalizeProwlarrUrl is idempotent on known hosts and rejects unknown hosts", () => {
  const random = mulberry32(0x20_26_12_04);
  const schemes = ["http", "https", "HTTP", "HTTPS"] as const;
  const prefixes = ["", "/prowlarr"] as const;

  const subpaths = [
    "",
    "/",
    "/1/",
    "/42/api",
    "/prowlarr",
    "/prowlarr/9/",
  ] as const;

  const pads = ["", " ", "  \t"] as const;

  for (let index = 0; index < 200; index += 1) {
    const prefix = pick(prefixes, random);
    const baseUrl = `http://127.0.0.1:24696${prefix}`;
    const targetBase = stripTrailingSlashes(baseUrl);
    const domain = testTargets.prowlarrDomain;
    const hosts = prowlarrHosts(baseUrl, domain);

    const authority = pick(
      [
        domain,
        domain.toUpperCase(),
        `${domain}:80`,
        `${domain}:443`,
        "127.0.0.1:24696",
        "LOCALHOST:24696",
        "localhost:24696",
      ],
      random,
    );

    const raw = `${pick(pads, random)}${pick(schemes, random)}://${authority}${pick(subpaths, random)}${pick(pads, random)}`;
    const once = normalizeProwlarrUrl(raw, baseUrl, hosts);
    assert.ok(once !== null, `expected known host to normalize: ${raw}`);
    assert.ok(
      once === targetBase || once.startsWith(`${targetBase}/`),
      `unexpected normalized URL ${once} for ${raw}`,
    );
    assert.equal(normalizeProwlarrUrl(once, baseUrl, hosts), once);

    const unknown = `${pick(schemes, random)}://other-${index}.invalid${pick(subpaths, random)}`;
    assert.equal(normalizeProwlarrUrl(unknown, baseUrl, hosts), null);
  }
});

test("property: setFields round-trips values and stripMasked is invariant under secret rotation", () => {
  const random = mulberry32(0x5e_ed_12_04);

  for (let index = 0; index < 200; index += 1) {
    const keyName = `field_${Math.floor(random() * 10)}`;
    const nextValue = Math.floor(random() * 10_000);

    const base = {
      fields: [
        { name: "baseUrl", value: "http://127.0.0.1:24696" },
        { name: "secretToken", privacy: "apiKey", value: `old-${index}` },
      ],
    };

    const updated = setFields(base, { [keyName]: nextValue }, true);
    assert.equal(getField(updated, keyName), nextValue);
    assert.deepEqual(stripMasked(stripMasked(updated)), stripMasked(updated));

    const rotatedA = setFields(
      updated,
      { apiKey: `key-a-${index}`, secretToken: `tok-a-${index}` },
      true,
    );

    const rotatedB = setFields(
      updated,
      { apiKey: `key-b-${index}`, secretToken: `tok-b-${index}` },
      true,
    );

    assert.deepEqual(stripMasked(rotatedA), stripMasked(rotatedB));
  }
});

test("property: patchRecord is idempotent, preserves unmanaged keys, and detects exact drift", () => {
  const random = mulberry32(0x20_26_12_27);
  const allKeys = ["a", "b", "c", "d", "e"] as const;

  for (let index = 0; index < 200; index += 1) {
    const current: Record<string, unknown> = {
      id: 1,
      unmanaged: `keep-${index}`,
    };

    const desired: Record<string, unknown> = {};

    for (const key of allKeys) {
      current[key] = random() < 0.5 ? true : Math.floor(random() * 4);

      if (random() < 0.6) {
        desired[key] = random() < 0.5 ? true : Math.floor(random() * 4);
      }
    }

    const before = structuredClone(current);
    const first = patchRecord(current, desired);
    assert.deepEqual(current, before);
    assert.equal(first.next["unmanaged"], `keep-${index}`);
    assert.equal(first.next["id"], 1);

    const isExpectedChanged = Object.entries(desired).some(
      ([key, value]) => current[key] !== value,
    );

    assert.equal(first.changed, isExpectedChanged);

    for (const [key, value] of Object.entries(desired)) {
      assert.equal(first.next[key], value);
    }

    const second = patchRecord(first.next, desired);
    assert.equal(second.changed, false);
    assert.deepEqual(second.next, first.next);
  }
});
