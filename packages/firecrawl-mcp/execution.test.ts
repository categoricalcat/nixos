import assert from "node:assert/strict";
import { after, afterEach, mock, test } from "node:test";
import { setTimeout as delay } from "node:timers/promises";

import { HttpError, parseRetryAfterMs } from "../ts-lib/http.ts";
import { fromPromise, Result, withCleanup } from "../ts-lib/outcome.ts";
import { compareCodeUnit } from "../ts-lib/strings.ts";
import {
  ACTIVE_LEASE_MS,
  type Backend,
  httpError,
  QUEUE_WAIT_MS,
  readBody,
  scheduled,
  work,
} from "./execution.ts";
import { closePool, resetSchemaCheck, transaction } from "./postgres.ts";

interface HeldPermit {
  readonly promise: Promise<string>;
  readonly release: () => void;
  readonly started: Promise<void>;
}

function holdScheduled(backend: Backend, url: string): HeldPermit {
  const started = Promise.withResolvers<void>();
  const gate = Promise.withResolvers<void>();

  const promise = scheduled(backend, url, async () => {
    started.resolve();
    await gate.promise;
    return url;
  });

  return {
    promise,
    release: () => {
      gate.resolve();
    },
    started: started.promise,
  };
}

function setEnvironment(name: string, value: string | undefined) {
  if (value === undefined) delete process.env[name];
  else process.env[name] = value;
}

async function waitForPermitCount(expected: number): Promise<void> {
  for (let attempt = 0; attempt < 50; attempt++) {
    const count = await transaction(async (tx) => {
      const { rows } = await tx.query<{ count: string }>(
        "SELECT count(*)::text AS count FROM mcp_v1.permits",
      );

      return Number(rows[0]?.count ?? "0");
    });

    if (count >= expected) return;
    await delay(20);
  }

  throw new Error(`Timed out waiting for ${expected} permits`);
}

afterEach(async () => {
  await fromPromise(
    transaction(async (tx) => {
      await tx.query("DELETE FROM mcp_v1.permits");
      await tx.query("DELETE FROM mcp_v1.pacing");
    }),
  );
});

after(async () => {
  await closePool();
});

test("response limits count UTF-8 bytes and cancel oversized streams", async () => {
  assert.equal(await readBody(new Response("é"), 2), "é");
  let isCancelled = false;

  const body = new ReadableStream<Uint8Array>({
    cancel() {
      isCancelled = true;
    },
    start(controller) {
      controller.enqueue(new Uint8Array(3));
    },
  });

  await assert.rejects(readBody(new Response(body), 2), /upstream_body_limit/);
  assert.equal(isCancelled, true);
  assert.equal(body.locked, false);
});

test("upstream errors preserve method, status and retry delay", () => {
  const response = new Response(null, {
    headers: { "Retry-After": "2" },
    status: 429,
  });

  const error = httpError(response, "limited", "POST");
  assert.equal(error.status, 429);
  assert.equal(error.method, "POST");
  assert.equal(error.retryAfterMs, 2000);
});

test("Retry-After accepts delta seconds and HTTP dates and never goes negative", () => {
  assert.equal(parseRetryAfterMs(null), 0);
  assert.equal(parseRetryAfterMs("2"), 2000);
  assert.equal(parseRetryAfterMs("Thu, 01 Jan 1970 00:00:03 GMT", 1000), 2000);
  assert.equal(parseRetryAfterMs("Thu, 01 Jan 1970 00:00:01 GMT", 5000), 0);
  assert.equal(parseRetryAfterMs("soon"), 0);
});

test("scheduler preserves FIFO ticket order under backend saturation", async () => {
  const order: string[] = [];
  const first = holdScheduled("media", "https://fifo-1.example");
  await first.started;

  const second = scheduled("media", "https://fifo-2.example", () => {
    order.push("second");
    return Promise.resolve("second");
  });

  await waitForPermitCount(2);

  const third = scheduled("media", "https://fifo-3.example", () => {
    order.push("third");
    return Promise.resolve("third");
  });

  await waitForPermitCount(3);
  first.release();
  await Promise.all([first.promise, second, third]);
  assert.deepEqual(order, ["second", "third"]);
});

test("origin saturation allows distinct origins to skip ahead without head-of-line blocking", async () => {
  const held = [
    holdScheduled("web", "https://hot.example/1"),
    holdScheduled("web", "https://hot.example/2"),
  ];

  await Promise.all(held.map((entry) => entry.started));
  const timeline: string[] = [];

  const blocked = scheduled("web", "https://hot.example/3", () => {
    timeline.push("hot-3");
    return Promise.resolve("hot-3");
  });

  await waitForPermitCount(3);

  const other = await scheduled("web", "https://other.example/1", () => {
    timeline.push("other-1");
    return Promise.resolve("other-1");
  });

  assert.equal(other, "other-1");
  assert.deepEqual(timeline, ["other-1"]);

  for (const entry of held) entry.release();
  await Promise.all([...held.map((entry) => entry.promise), blocked]);
  assert.deepEqual(timeline, ["other-1", "hot-3"]);
});

test("global and per-backend caps isolate backends and prevent starvation", async () => {
  const held = [
    holdScheduled("web", "https://w1.example"),
    holdScheduled("web", "https://w2.example"),
    holdScheduled("web", "https://w3.example"),
    holdScheduled("web", "https://w4.example"),
    holdScheduled("web", "https://w5.example"),
    holdScheduled("search", "https://s1.example"),
    holdScheduled("search", "https://s2.example"),
    holdScheduled("search", "https://s3.example"),
  ];

  await withCleanup(
    async () => {
      await Promise.all(held.map((entry) => entry.started));
      let didDocumentStart = false;

      const blockedDocument = scheduled(
        "document",
        "https://global.example",
        () => {
          didDocumentStart = true;
          return Promise.resolve("doc");
        },
      );

      await waitForPermitCount(9);
      assert.equal(didDocumentStart, false);

      held[0]?.release();
      assert.equal(await blockedDocument, "doc");
      assert.equal(didDocumentStart, true);
    },
    async () => {
      for (const entry of held) entry.release();
      await Promise.allSettled(held.map((entry) => entry.promise));
    },
  );
});

test("429 cooldowns propagate across calls and expired leases are reaped", async () => {
  await assert.rejects(
    scheduled("document", "https://rate.example/1", () =>
      Promise.reject(
        new HttpError("GET", "https://rate.example/1", 429, "limited", 1100),
      ),
    ),
    /limited/,
  );

  const startedAt = Date.now();
  await scheduled("document", "https://rate.example/2", () =>
    Promise.resolve("ok"),
  );
  assert.ok(Date.now() - startedAt >= 800);

  await transaction(async (tx) => {
    await tx.query(
      `INSERT INTO mcp_v1.permits (id, backend, origin, active, expires)
       VALUES (gen_random_uuid(), 'media', 'stale', true, clock_timestamp() - interval '5 seconds')`,
    );
  });

  const reaped = await scheduled("media", "https://fresh.example", () =>
    Promise.resolve("reaped"),
  );

  assert.equal(reaped, "reaped");
});

test("leases bound active work, abort cleans permits, outage fails closed, and metrics omit URLs", async () => {
  assert.equal(ACTIVE_LEASE_MS, 150_000);
  assert.equal(QUEUE_WAIT_MS, 30_000);

  await scheduled("document", "https://lease.example", async () => {
    const remainingSeconds = await transaction(async (tx) => {
      const { rows } = await tx.query<{ seconds: number }>(
        `SELECT extract(epoch FROM expires - clock_timestamp()) AS seconds
         FROM mcp_v1.permits
         WHERE active`,
      );

      return rows[0]?.seconds ?? 0;
    });

    assert.ok(remainingSeconds > 130 && remainingSeconds <= 155);
  });

  const controller = new AbortController();

  await withCleanup(
    async () => {
      await work.run(
        { running: () => {}, signal: controller.signal },
        async () => {
          const outcome = await fromPromise(
            scheduled("document", "https://abort.example", async () => {
              controller.abort(new Error("caller_cancelled"));
              await delay(500);
              return "unreachable";
            }),
          );

          assert.equal(Result.isFailure(outcome), true);
        },
      );

      const remaining = await transaction(async (tx) => {
        const { rows } = await tx.query<{ count: string }>(
          "SELECT count(*)::text AS count FROM mcp_v1.permits",
        );

        return Number(rows[0]?.count ?? "0");
      });

      assert.equal(remaining, 0);
    },
    () => {
      if (!controller.signal.aborted) controller.abort();
    },
  );

  const originalSocket = process.env["FIRECRAWL_QUEUE_SOCKET"];
  let didRunDuringOutage = false;

  await withCleanup(
    async () => {
      process.env["FIRECRAWL_QUEUE_SOCKET"] =
        `${process.env["TMPDIR"]}/missing-pg-socket`;

      await assert.rejects(
        scheduled("web", "https://outage.example", () => {
          didRunDuringOutage = true;
          return Promise.resolve("x");
        }),
      );

      assert.equal(didRunDuringOutage, false);
    },
    () => {
      setEnvironment("FIRECRAWL_QUEUE_SOCKET", originalSocket);
      resetSchemaCheck();
    },
  );

  assert.equal(
    await scheduled("web", "https://recovered.example", () =>
      Promise.resolve("recovered"),
    ),
    "recovered",
  );

  const originalMetrics = process.env["FIRECRAWL_METRICS"];
  const logged: string[] = [];

  const errorMock = mock.method(console, "error", (...values: unknown[]) => {
    logged.push(values.map(String).join(" "));
  });

  await withCleanup(
    async () => {
      process.env["FIRECRAWL_METRICS"] = "1";

      await scheduled("web", "https://secret.example/private?token=abc", () =>
        Promise.resolve("ok"),
      );
    },
    () => {
      setEnvironment("FIRECRAWL_METRICS", originalMetrics);
      errorMock.mock.restore();
    },
  );

  const entry = JSON.parse(logged.at(-1) ?? "{}") as Record<string, unknown>;
  assert.deepEqual(Object.keys(entry).toSorted(compareCodeUnit), [
    "backend",
    "outcome",
    "queueMs",
    "serviceMs",
  ]);
  assert.equal(
    logged.some((line) => line.includes("secret.example")),
    false,
  );
});
