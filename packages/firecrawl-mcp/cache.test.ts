// Cache behavior across the tool surface: key canonicalization, the
// age-based serve-vs-revalidate rule (entries themselves never expire),
// refresh at maxAge: 0, and the never-store rules for degraded answers.
// Runs against the shared mock transport with a per-file cache
// scope, cleared between tests (test-support.ts).

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { mock, test } from "node:test";

import { isRecord } from "../ts-lib/guards.ts";
import { withCleanup } from "../ts-lib/outcome.ts";
import { compareCodeUnit } from "../ts-lib/strings.ts";
import { mulberry32, shuffle } from "../ts-lib/test-support.ts";
import {
  callTool,
  fixtureConfig,
  jsonResponse,
  listTools,
  mockState,
  searxBody,
  SEARXNG,
  toolText,
} from "./test-support.ts";

const { cacheClear, cacheKey, cacheRead, cacheWrite } =
  await import("./cache.ts");

const { transaction } = await import("./postgres.ts");
const HOUR_MS = 3_600_000;

async function readPayload(key: string) {
  const { hit } = await cacheRead(key, 60_000);
  return hit?.payload ?? null;
}

function setEnvironment(name: string, value: string | undefined) {
  if (value === undefined) delete process.env[name];
  else process.env[name] = value;
}

const markdownResponse = (markdown: string) =>
  jsonResponse(JSON.stringify({ data: { markdown }, success: true }));

test("cache keys canonicalize record order, keep array order, and include the tool", () => {
  assert.equal(
    cacheKey(
      "scrape",
      Object.fromEntries([
        ["c", { d: 2, e: 3 }],
        ["b", [1, 2]],
        ["a", 1],
      ]),
    ),
    cacheKey("scrape", { a: 1, b: [1, 2], c: { d: 2, e: 3 } }),
  );
  assert.notEqual(
    cacheKey("scrape", { formats: ["markdown", "links"], url: "https://a" }),
    cacheKey("scrape", { formats: ["links", "markdown"], url: "https://a" }),
  );
  assert.notEqual(
    cacheKey("map", { url: "https://a" }),
    cacheKey("scrape", { url: "https://a" }),
  );
});

// --- seeded property ---------------------------------------------------------

const SEED = 0x20_26_11_30;
const CASES = 200;

// Record-key order reshuffled at every nesting level; arrays pass through
// untouched (their order is part of cache identity).
const shuffledRecord = (
  record: Record<string, unknown>,
  random: () => number,
): Record<string, unknown> => {
  const shuffled: Record<string, unknown> = {};

  const keys = shuffle(Object.keys(record), random);

  for (const key of keys) {
    const value = record[key];
    shuffled[key] = isRecord(value) ? shuffledRecord(value, random) : value;
  }

  return shuffled;
};

test("property: record-key order never changes a cache key; array order always does", () => {
  const random = mulberry32(SEED);

  const request = {
    excludeTags: ["nav"],
    formats: ["markdown", "links"],
    nested: { a: { y: 2, z: 1 }, b: [1, 2, 3] },
    onlyMainContent: false,
    timeout: 30_000,
    url: "https://example.com/page",
    waitFor: 500,
  };

  for (let index = 0; index < CASES; index += 1) {
    const shuffled = shuffledRecord(request, random);
    assert.equal(
      cacheKey("scrape", shuffled),
      cacheKey("scrape", request),
      `case ${index} (seed ${SEED})`,
    );
    assert.notEqual(
      cacheKey("scrape", { ...shuffled, formats: ["links", "markdown"] }),
      cacheKey("scrape", shuffled),
      `case ${index} (seed ${SEED})`,
    );
  }
});

test("scrape stores a clean page, serves it within maxAge, and revalidates at maxAge: 0", async () => {
  let markdown = "# one";
  mockState.handler = () => markdownResponse(markdown);
  mockState.fetchCount = 0;

  const arguments_ = { url: "https://example.com/page" };
  assert.equal(toolText(await callTool("scrape", arguments_)), "# one");
  assert.match(
    toolText(await callTool("scrape", arguments_)),
    /^# one\n\n\[cached 0s ago; pass maxAge: 0 to revalidate\]$/,
  );
  assert.equal(mockState.fetchCount, 1);

  markdown = "# two";
  assert.equal(
    toolText(await callTool("scrape", { ...arguments_, maxAge: 0 })),
    "# two",
  );
  assert.equal(mockState.fetchCount, 2);

  // The revalidated page replaced the stored one.
  assert.match(
    toolText(await callTool("scrape", arguments_)),
    /^# two\n\n\[cached /,
  );
});

test("age decides serve vs revalidate; a huge maxAge pins the entry", async () => {
  const start = Date.now();
  mock.timers.enable({ apis: ["Date"], now: start });

  await withCleanup(
    async () => {
      let markdown = "# old";
      mockState.handler = () => markdownResponse(markdown);

      const arguments_ = { url: "https://example.com/aging" };
      await callTool("scrape", arguments_);
      markdown = "# new";
      mock.timers.tick(2 * HOUR_MS);

      // Younger than the default 24h: served from the store.
      assert.match(
        toolText(await callTool("scrape", arguments_)),
        /^# old\n\n\[cached 2h ago/,
      );
      // Older than maxAge 1h: revalidated and replaced.
      assert.equal(
        toolText(await callTool("scrape", { ...arguments_, maxAge: HOUR_MS })),
        "# new",
      );

      // Entries never expire: 40 days on, a huge maxAge still serves it.
      mock.timers.tick(40 * 24 * HOUR_MS);
      markdown = "# never fetched";
      assert.match(
        toolText(
          await callTool("scrape", {
            ...arguments_,
            maxAge: Number.MAX_SAFE_INTEGER,
          }),
        ),
        /^# new\n\n\[cached 40d ago/,
      );

      // Boundary: age === maxAge still serves (the rule is <=). The "# new"
      // entry was stored at t0+2h; this call happens exactly 40d+1h later.
      mock.timers.tick(HOUR_MS);
      assert.match(
        toolText(
          await callTool("scrape", {
            ...arguments_,
            maxAge: 40 * 24 * HOUR_MS + HOUR_MS,
          }),
        ),
        /^# new\n\n\[cached 40d ago/,
      );
    },
    () => {
      mock.timers.reset();
    },
  );
});

test("degraded scrapes are never stored", async () => {
  mockState.handler = () =>
    jsonResponse(
      JSON.stringify({
        data: { markdown: "# w", warning: "fell back to stealthProxy" },
        success: true,
      }),
    );
  mockState.fetchCount = 0;

  const arguments_ = { url: "https://example.com/degraded" };
  await callTool("scrape", arguments_);
  await callTool("scrape", arguments_);
  assert.equal(mockState.fetchCount, 2);
});

test("map stores a clean answer, but never one with a warning", async () => {
  const clean = JSON.stringify({
    id: "m",
    links: ["https://a"],
    success: true,
  });

  mockState.handler = () => jsonResponse(clean);
  mockState.fetchCount = 0;

  const arguments_ = { url: "https://map.example" };
  assert.equal(toolText(await callTool("map", arguments_)), clean);
  assert.equal(toolText(await callTool("map", arguments_)), clean);
  assert.equal(mockState.fetchCount, 1);

  mockState.handler = () =>
    jsonResponse(
      JSON.stringify({
        links: ["https://a"],
        success: true,
        warning: "try mapping the base domain",
      }),
    );
  const warned = { url: "https://warn.example" };
  await callTool("map", warned);
  await callTool("map", warned);
  assert.equal(mockState.fetchCount, 3);
});

test("search stores a clean envelope, but never one with unresponsive engines", async () => {
  const clean = searxBody({
    results: [{ title: "t", url: "https://x" }],
  });

  mockState.handler = (url) =>
    jsonResponse(url === `${SEARXNG}/config` ? fixtureConfig : clean);
  await listTools(); // prime the /config listing
  mockState.fetchCount = 0;

  const arguments_ = { query: "cache me" };
  assert.equal(toolText(await callTool("search", arguments_)), clean);
  assert.equal(toolText(await callTool("search", arguments_)), clean);
  assert.equal(mockState.fetchCount, 1);

  const partial = searxBody({
    results: [{ title: "t", url: "https://x" }],
    unresponsive_engines: [["brave", "timeout"]],
  });

  mockState.handler = () => jsonResponse(partial);
  const degraded = { query: "partial answer" };
  await callTool("search", degraded);
  await callTool("search", degraded);
  assert.equal(mockState.fetchCount, 3);
});

test("a stored JSON scrape is served as valid JSON without a cache note", async () => {
  const arguments_ = { formats: ["html"], url: "https://example.org/doc" };
  const data = { html: "<p>test</p>" };
  mockState.handler = () =>
    jsonResponse(JSON.stringify({ data, success: true }));

  for (let index = 0; index < 2; index++) {
    const result = await callTool("scrape", arguments_);
    assert.deepEqual(JSON.parse(toolText(result)), data);
  }
});

test("a stale refresh cannot overwrite a later generation", async () => {
  const first = await cacheRead("race", 0);
  const next = await cacheRead("race", 0);
  await cacheWrite(next, "new");
  await cacheWrite(first, "old");
  const latest = await cacheRead("race", 60_000);
  assert.equal(latest.hit?.payload, "new");
});

test("byte-cap eviction removes the oldest entries first and skips entries over 8 MiB", async () => {
  const forty = "a".repeat(40);
  const first = await cacheRead("evict-1", 0);
  await cacheWrite(first, forty);
  const second = await cacheRead("evict-2", 0);
  await cacheWrite(second, forty);
  const third = await cacheRead("evict-3", 0);
  await cacheWrite(third, forty, 85);

  assert.equal(await readPayload("evict-1"), null);
  assert.equal(await readPayload("evict-2"), forty);
  assert.equal(await readPayload("evict-3"), forty);

  const oversized = await cacheRead("too-large", 0);
  await cacheWrite(oversized, "x".repeat(8 * 1024 * 1024 + 1));
  assert.equal(await readPayload("too-large"), null);
});

test("cache isolates scope tags, session users, and v1 key prefixes", async () => {
  const originalScope = process.env["FIRECRAWL_CACHE_SCOPE"];
  const originalUser = process.env["FIRECRAWL_QUEUE_USER"];
  const scopedKey = cacheKey("scrape", { url: "https://example.org/isolated" });
  assert.match(scopedKey, /^v1:scrape:[0-9a-f]{64}$/);

  await withCleanup(
    async () => {
      process.env["FIRECRAWL_CACHE_SCOPE"] = "scope-a";
      await cacheWrite(await cacheRead(scopedKey, 0), "from-scope-a");
      process.env["FIRECRAWL_CACHE_SCOPE"] = "scope-b";
      assert.equal(await readPayload(scopedKey), null);

      process.env["FIRECRAWL_CACHE_SCOPE"] = "scope-a";
      process.env["FIRECRAWL_QUEUE_USER"] = "yi";
      assert.equal(await readPayload(scopedKey), null);
      await cacheWrite(await cacheRead(scopedKey, 0), "from-yi");
      assert.equal(await readPayload(scopedKey), "from-yi");
      await cacheClear();
    },
    async () => {
      setEnvironment("FIRECRAWL_QUEUE_USER", originalUser);
      setEnvironment("FIRECRAWL_CACHE_SCOPE", "scope-a");
      await cacheClear();
      setEnvironment("FIRECRAWL_CACHE_SCOPE", originalScope);
    },
  );
});

test("concurrent cache writers converge deterministically on the highest generation", async () => {
  const next = mulberry32(42);

  const readers = await Promise.all(
    Array.from(
      { length: 8 },
      async () => await cacheRead("concurrent-race", 0),
    ),
  );

  let highest = readers[0]!;

  for (const entry of readers) {
    if (BigInt(entry.generation ?? "0") > BigInt(highest.generation ?? "0")) {
      highest = entry;
    }
  }

  const ordered = shuffle(readers, next);

  await Promise.all(
    ordered.map(async (entry, index) => {
      await Promise.resolve(index);
      await cacheWrite(entry, `payload-${entry.generation}`);
    }),
  );

  const final = await cacheRead("concurrent-race", 60_000);
  assert.equal(final.hit?.payload, `payload-${highest.generation}`);
});

test("cache outages fall back gracefully and clock rewind never produces negative age", async () => {
  const originalSocket = process.env["FIRECRAWL_QUEUE_SOCKET"];

  await withCleanup(
    async () => {
      process.env["FIRECRAWL_QUEUE_SOCKET"] =
        `${process.env["TMPDIR"]}/missing-pg-socket`;

      const degraded = await cacheRead("outage-key", 60_000);
      assert.deepEqual(degraded, {
        generation: null,
        hit: null,
        key: "outage-key",
      });
      await cacheWrite(
        { generation: "999", hit: null, key: "outage-key" },
        "x",
      );
    },
    () => {
      setEnvironment("FIRECRAWL_QUEUE_SOCKET", originalSocket);
    },
  );

  await withCleanup(
    async () => {
      mock.timers.enable({ apis: ["Date"] });
      mock.timers.setTime(2_000_000);
      await cacheWrite(await cacheRead("rewind-key", 0), "rewound");
      mock.timers.setTime(1_000_000);
      const { hit } = await cacheRead("rewind-key", 60_000);
      assert.deepEqual(hit, { ageMs: 0, payload: "rewound" });
    },
    () => {
      mock.timers.reset();
    },
  );
});

test("empty payloads are misses and SQLite is absent from runtime dependencies", async () => {
  const scope = process.env["FIRECRAWL_CACHE_SCOPE"] ?? "";

  await transaction(async (tx) => {
    await tx.query(
      `INSERT INTO mcp_v1.results (scope, key, payload, created, generation)
       VALUES (session_user::text || ':' || $1, $2, $3, $4, 1)`,
      [scope, "empty-bytes", Buffer.alloc(0), Date.now()],
    );
  });

  assert.equal(await readPayload("empty-bytes"), null);

  const packageJson = JSON.parse(
    readFileSync(new URL("package.json", import.meta.url), "utf8"),
  ) as { dependencies?: Record<string, string> };

  assert.deepEqual(
    Object.keys(packageJson.dependencies ?? {}).toSorted(compareCodeUnit),
    ["fflate", "pg", "saxes"],
  );

  for (const file of ["./cache.ts", "./execution.ts", "./postgres.ts"]) {
    const source = readFileSync(new URL(file, import.meta.url), "utf8");
    assert.equal(/sqlite/i.test(source), false, file);
  }
});
