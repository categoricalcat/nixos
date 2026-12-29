import { AsyncLocalStorage } from "node:async_hooks";
import { createHash, randomInt, randomUUID } from "node:crypto";
import { setTimeout as delay } from "node:timers/promises";

import { readStreamBytes } from "../ts-lib/fs.ts";
import {
  combineTimeoutSignal,
  HttpError,
  parseRetryAfterMs,
} from "../ts-lib/http.ts";
import {
  fromAsync,
  fromPromise,
  Result,
  withCleanup,
} from "../ts-lib/outcome.ts";
import { locks, transaction, type TxClient } from "./postgres.ts";

export const work = new AsyncLocalStorage<{
  running: () => void;
  signal: AbortSignal;
}>();

export const QUEUE_WAIT_MS = 30_000;
export const ACTIVE_LEASE_MS = 150_000;

export function attemptSignal(ms: number) {
  return combineTimeoutSignal(ms, work.getStore()?.signal);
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

export type Backend = keyof typeof backendMax;
const interval = limit("INTERVAL_MS", 100);
const now = () => Number(process.hrtime.bigint() / 1_000_000n);

export function httpError(response: Response, message: string, method = "GET") {
  return new HttpError(
    method,
    response.url,
    response.status,
    message,
    parseRetryAfterMs(response.headers.get("retry-after")),
  );
}

export async function readBody(response: Response, limit = 16 * 1024 * 1024) {
  if (!response.body) return "";

  const bytes = await readStreamBytes(
    response.body,
    limit,
    "upstream_body_limit",
  );

  return bytes.toString();
}

export async function scheduled<T>(
  backend: Backend,
  url: string,
  action: () => Promise<T>,
): Promise<T> {
  const store = work.getStore();
  const signal = store?.signal;
  signal?.throwIfAborted();

  const origin = url
    ? createHash("sha256").update(new URL(url).origin).digest("hex")
    : "";

  const id = randomUUID();
  const submitted = now();
  const deadline = submitted + QUEUE_WAIT_MS;

  const inserted = await fromPromise(
    transaction(async (tx) => {
      await lockPermits(tx);

      const { rowCount } = await tx.query(
        `
          INSERT INTO mcp_v1.permits (id, backend, origin, expires)
          SELECT $1::uuid, $2::text, $3::text, clock_timestamp() + interval '30 seconds'
          WHERE (SELECT count(*) FROM mcp_v1.permits) < $4
        `,
        [id, backend, origin, capacity],
      );

      return rowCount === 1;
    }, signal),
  );

  if (Result.isFailure(inserted)) {
    // If the commit landed before abort/timeout, clean up so an orphaned lowest
    // ticket cannot head-of-line block the backend for its 30s lease.
    await fromPromise(
      transaction((tx) =>
        tx.query("DELETE FROM mcp_v1.permits WHERE id = $1::uuid", [id]),
      ),
    );
    throw inserted.failure;
  }

  if (!inserted.success) throw new Error("queue_full: retry after 1s");
  let started = 0;
  let outcome = "success";

  const result = await fromAsync(async () => {
    started = await waitForPermit(id, backend, deadline);
    store?.running();
    const leaseSignal = combineTimeoutSignal(ACTIVE_LEASE_MS, signal);

    return await work.run(
      { running: store?.running ?? (() => {}), signal: leaseSignal },
      async () => await runWithAbort(action, leaseSignal),
    );
  });

  if (Result.isFailure(result)) {
    outcome = signal?.aborted ? "aborted" : "failed";

    if (await didCoolDown(backend, result.failure)) outcome = "limited";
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
    transaction((tx) =>
      tx.query("DELETE FROM mcp_v1.permits WHERE id = $1::uuid", [id]),
    ),
  );

  if (Result.isFailure(released)) {
    console.error("PostgreSQL permit release failed");
  }

  if (Result.isFailure(result)) throw result.failure;

  return result.success;
}

async function didAcquire(
  id: string,
  backend: Backend,
  signal: AbortSignal | undefined,
): Promise<boolean> {
  return await transaction(async (tx) => {
    await lockPermits(tx);

    const { rowCount } = await tx.query(
      `
        WITH candidate AS (
          SELECT p.id
          FROM mcp_v1.permits p
          WHERE NOT p.active
            AND p.backend = $2
            AND NOT EXISTS (
              SELECT 1 FROM mcp_v1.pacing pc
              WHERE pc.backend = p.backend AND pc.ready > clock_timestamp()
            )
            AND (SELECT count(*) FROM mcp_v1.permits WHERE active) < $3
            AND (
              SELECT count(*) FROM mcp_v1.permits
              WHERE active AND backend = p.backend
            ) < $4
            AND (
              p.origin = '' OR (
                SELECT count(*) FROM mcp_v1.permits
                WHERE active AND origin = p.origin
              ) < $5
            )
          ORDER BY p.ticket
          LIMIT 1
        ),
        granted AS (
          UPDATE mcp_v1.permits
          SET active = true,
              expires = clock_timestamp() + interval '150 seconds'
          WHERE id = $1::uuid
            AND id IN (SELECT id FROM candidate)
          RETURNING backend
        )
        INSERT INTO mcp_v1.pacing (backend, ready)
        SELECT backend, clock_timestamp() + ($6::double precision * interval '1 millisecond')
        FROM granted
        ON CONFLICT (backend) DO UPDATE
          SET ready = greatest(mcp_v1.pacing.ready, excluded.ready)
        RETURNING 1
      `,
      [id, backend, globalMax, backendMax[backend], originMax, interval],
    );

    return rowCount === 1;
  }, signal);
}

async function didCoolDown(backend: Backend, error: unknown): Promise<boolean> {
  if (!(error instanceof HttpError)) return false;
  if (error.status !== 429 && error.status !== 503) return false;
  const retryMs = error.retryAfterMs;

  const ms = Math.min(
    86_400_000,
    Math.max(1000, Number.isFinite(retryMs) ? retryMs : 0),
  );

  const updated = await fromPromise(
    transaction(async (tx) => {
      await lockPermits(tx);
      await tx.query(
        `
          INSERT INTO mcp_v1.pacing (backend, ready)
          VALUES ($1, clock_timestamp() + ($2::double precision * interval '1 millisecond'))
          ON CONFLICT (backend) DO UPDATE
            SET ready = greatest(mcp_v1.pacing.ready, excluded.ready)
        `,
        [backend, ms],
      );
    }),
  );

  return Result.isSuccess(updated);
}

async function lockPermits(tx: TxClient): Promise<void> {
  await tx.query("SELECT pg_advisory_xact_lock($1)", [locks.permits]);
  await tx.query(
    "DELETE FROM mcp_v1.permits WHERE expires <= clock_timestamp()",
  );
}

async function runWithAbort<T>(
  action: () => Promise<T>,
  signal: AbortSignal,
): Promise<T> {
  signal.throwIfAborted();
  let onAbort: (() => void) | undefined;

  const aborted = new Promise<never>((_resolve, reject) => {
    const fail = () => {
      reject(
        signal.reason instanceof Error
          ? signal.reason
          : new Error(String(signal.reason)),
      );
    };

    onAbort = fail;
    signal.addEventListener("abort", fail, { once: true });
    if (signal.aborted) fail();
  });

  return await withCleanup(
    async () => await Promise.race([action(), aborted]),
    () => {
      if (onAbort !== undefined) {
        signal.removeEventListener("abort", onAbort);
      }
    },
  );
}

async function waitForPermit(
  id: string,
  backend: Backend,
  deadline: number,
): Promise<number> {
  const signal = work.getStore()?.signal;

  while (now() < deadline) {
    signal?.throwIfAborted();

    if (await didAcquire(id, backend, signal)) {
      signal?.throwIfAborted();
      const started = now();
      if (started < deadline) return started;
      break;
    }

    await delay(randomInt(250, 500), undefined, { signal });
  }

  throw new Error("queue_timeout");
}
