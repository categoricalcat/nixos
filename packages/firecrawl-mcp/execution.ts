import { AsyncLocalStorage } from "node:async_hooks";
import { createHash, randomInt, randomUUID } from "node:crypto";
import { setTimeout as delay } from "node:timers/promises";

import { fromAsync, fromPromise, withCleanup } from "./outcome.ts";
import { transaction } from "./postgres.ts";

export const work = new AsyncLocalStorage<{
  running: () => void;
  signal: AbortSignal;
}>();

export function attemptSignal(ms: number) {
  const signal = work.getStore()?.signal;
  const timeout = AbortSignal.timeout(ms);
  return signal ? AbortSignal.any([signal, timeout]) : timeout;
}

function limit(name: string, fallback: number) {
  const value = Number(process.env["FIRECRAWL_" + name] ?? fallback);

  if (!Number.isSafeInteger(value) || value < 1 || value > 10_000) {
    throw new Error("Invalid scheduler setting " + name);
  }

  return value;
}

const capacity = limit("CAPACITY", 128);
const globalMax = limit("ACTIVE", 8);
const originMax = limit("ORIGIN", 2);

const backendMax = {
  config: 1,
  document: limit("DOCUMENT", 2),
  media: limit("MEDIA", 1),
  search: limit("SEARCH", 3),
  web: limit("WEB", 5),
};

type Backend = keyof typeof backendMax;
const interval = limit("INTERVAL_MS", 100);
const now = () => Number(process.hrtime.bigint() / 1_000_000n);

const lock = `
  SELECT pg_advisory_xact_lock(471102);
  DELETE FROM permits WHERE expires <= clock_timestamp();
`;

export function httpError(response: Response, message: string) {
  return Object.assign(new Error(message), {
    retryAfterMs: retryAfter(response.headers.get("retry-after")),
    status: response.status,
  });
}

export async function readBody(response: Response, limit = 16 * 1024 * 1024) {
  if (!response.body) return "";
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let bytes = 0;

  return await withCleanup(
    async () => {
      for (;;) {
        const { done, value } = await reader.read();
        if (done) return Buffer.concat(chunks).toString();
        bytes += value.byteLength;

        if (bytes > limit) {
          await reader.cancel();
          throw new RangeError("upstream_body_limit");
        }

        chunks.push(value);
      }
    },
    () => {
      reader.releaseLock();
    },
  );
}

export function retryAfter(value: null | string, time = Date.now()) {
  if (!value) return 0;

  const ms = /^\d+$/.test(value)
    ? Number(value) * 1000
    : Date.parse(value) - time;

  return Number.isNaN(ms) ? 0 : Math.max(0, ms);
}

export async function scheduled<T>(
  backend: Backend,
  url: string,
  action: () => Promise<T>,
) {
  const signal = work.getStore()?.signal;
  signal?.throwIfAborted();

  const origin = url
    ? createHash("sha256").update(new URL(url).origin).digest("hex")
    : "";

  const id = randomUUID();
  const submitted = now();
  const deadline = submitted + 30_000;

  const inserted = await fromPromise(
    transaction(
      `${lock}
    INSERT INTO permits(id,backend,origin,expires)
    SELECT '${id}','${backend}','${origin}',clock_timestamp()+interval '30 seconds'
    WHERE (SELECT count(*) FROM permits)<${capacity} RETURNING 1;
  `,
      signal,
    ),
  );

  if (!inserted.ok) {
    // If psql committed before abort/timeout, clean up so an orphaned lowest
    // ticket cannot head-of-line block the backend for its 30s lease.
    await fromPromise(transaction(`DELETE FROM permits WHERE id='${id}';`));
    throw inserted.error;
  }

  if (inserted.value !== "1") throw new Error("queue_full: retry after 1s");
  let started = 0;
  let outcome = "success";

  const result = await fromAsync(async () => {
    started = await waitForPermit(id, backend, deadline);
    work.getStore()?.running();
    return await action();
  });

  if (!result.ok) {
    outcome = signal?.aborted ? "aborted" : "failed";

    if (await coolDown(backend, result.error)) outcome = "limited";
  }

  if (process.env["FIRECRAWL_METRICS"] === "1") {
    const ended = now();
    console.error(
      JSON.stringify({
        backend,
        outcome,
        queueMs: (started || ended) - submitted,
        serviceMs: started ? ended - started : 0,
      }),
    );
  }

  // Let the lease expire if cleanup fails. Replacing a completed POST's
  // result with a database error could prompt an unsafe replay.
  const released = await fromPromise(
    transaction(`DELETE FROM permits WHERE id='${id}';`),
  );

  if (!released.ok) {
    console.error("PostgreSQL permit release failed");
  }

  if (!result.ok) throw result.error;

  return result.value;
}

async function acquire(
  id: string,
  backend: Backend,
  signal: AbortSignal | undefined,
) {
  return (
    (await transaction(
      `${lock}
    WITH candidate AS (
      SELECT p.id FROM permits p
      WHERE NOT active AND backend='${backend}'
        AND NOT EXISTS (SELECT FROM pacing WHERE backend=p.backend AND ready>clock_timestamp())
        AND (SELECT count(*) FROM permits WHERE active) < ${globalMax}
        AND (SELECT count(*) FROM permits WHERE active AND backend=p.backend) < ${backendMax[backend]}
        AND (origin='' OR (SELECT count(*) FROM permits WHERE active AND origin=p.origin) < ${originMax})
      ORDER BY ticket LIMIT 1
    ), granted AS (
      UPDATE permits SET active=true, expires=clock_timestamp()+interval '150 seconds'
      WHERE id='${id}' AND id IN (SELECT id FROM candidate) RETURNING backend
    )
    INSERT INTO pacing SELECT backend,clock_timestamp()+interval '${interval} milliseconds' FROM granted
    ON CONFLICT(backend) DO UPDATE SET ready=excluded.ready RETURNING 1;
  `,
      signal,
    )) === "1"
  );
}

async function coolDown(backend: Backend, error: unknown) {
  if (
    !(error instanceof Error) ||
    !("retryAfterMs" in error) ||
    !("status" in error)
  ) {
    return false;
  }

  if (error.status !== 429 && error.status !== 503) return false;
  const retryMs = Number(error.retryAfterMs);

  const ms = Math.min(
    86_400_000,
    Math.max(1000, Number.isFinite(retryMs) ? retryMs : 0),
  );

  const updated = await fromPromise(
    transaction(`${lock} UPDATE pacing SET ready=greatest(ready,
      clock_timestamp()+interval '${ms} milliseconds') WHERE backend='${backend}';`),
  );

  return updated.ok;
}

async function waitForPermit(id: string, backend: Backend, deadline: number) {
  const signal = work.getStore()?.signal;

  while (now() < deadline) {
    signal?.throwIfAborted();

    if (await acquire(id, backend, signal)) {
      signal?.throwIfAborted();
      const started = now();
      if (started < deadline) return started;
      break;
    }

    await delay(randomInt(250, 500), undefined, { signal });
  }

  throw new Error("queue_timeout");
}
