/// <reference lib="es2024.promise" />
import { execFileWithStdin } from "../ts-lib/cli.ts";
import { fromPromise, Result, withCleanup } from "../ts-lib/outcome.ts";

// Serialize short transactions per stdio process. Never put payloads in argv.
// Bounds a queue turn plus execution; psql itself stops after five seconds.
const TRANSACTION_BUDGET_MS = 10_000;
const coordinator = { isInitialized: false, pending: Promise.resolve() };

export const locks = {
  cache: "SELECT pg_advisory_xact_lock(471101);",
  permits: "SELECT pg_advisory_xact_lock(471102);",
  schema: "SELECT pg_advisory_xact_lock(471100);",
};

const schema = `
  ${locks.schema}
  CREATE SCHEMA IF NOT EXISTS mcp_v1;
  CREATE TABLE IF NOT EXISTS mcp_v1.results (
    scope text, key text, payload bytea NOT NULL, created bigint NOT NULL,
    generation bigint NOT NULL, PRIMARY KEY(scope,key)
  );
  CREATE SEQUENCE IF NOT EXISTS mcp_v1.generation;
  CREATE TABLE IF NOT EXISTS mcp_v1.permits (
    ticket bigint GENERATED ALWAYS AS IDENTITY, id uuid PRIMARY KEY,
    backend text, origin text, active boolean DEFAULT false, expires timestamptz
  );
  CREATE TABLE IF NOT EXISTS mcp_v1.pacing (backend text PRIMARY KEY, ready timestamptz);
`;

export async function transaction(sql: string, signal?: AbortSignal) {
  const budget = AbortSignal.timeout(TRANSACTION_BUDGET_MS);
  const bound = signal ? AbortSignal.any([signal, budget]) : budget;
  bound.throwIfAborted();
  const previous = coordinator.pending;
  const { promise, resolve } = Promise.withResolvers<void>();
  coordinator.pending = promise;

  return await withCleanup(
    async () => {
      await turn(previous, bound);
      return await execute(sql, bound);
    },
    () => {
      // A cancelled waiter hands over only after its predecessor finishes, so
      // at most one psql runs per process and order is kept.
      void previous.then(resolve);
    },
  );
}

async function execute(sql: string, signal: AbortSignal): Promise<string> {
  signal.throwIfAborted();
  const database = process.env["FIRECRAWL_QUEUE_DB"];
  const socket = process.env["FIRECRAWL_QUEUE_SOCKET"];
  const login = process.env["FIRECRAWL_QUEUE_USER"];
  const binary = process.env["FIRECRAWL_PSQL"];

  if (!binary || database !== "firecrawl-mcp" || !socket?.startsWith("/")) {
    throw new Error("PostgreSQL coordinator not configured");
  }

  const input = `BEGIN;
      SET LOCAL ROLE "firecrawl-mcp";
      SET LOCAL search_path = pg_catalog, mcp_v1;
      SET LOCAL statement_timeout = '3s';
      ${coordinator.isInitialized ? "" : schema}
      ${sql}
      COMMIT;\n`;

  const result = await fromPromise(
    execFileWithStdin(
      binary,
      [
        "-XqAtw",
        "-v",
        "ON_ERROR_STOP=1",
        "-h",
        socket,
        "-d",
        database,
        ...(login === database ? ["-U", login] : []),
      ],
      input,
      {
        env: { PGCLIENTENCODING: "utf8" },
        maxBuffer: 20 * 1024 * 1024,
        signal,
        timeout: 5000,
      },
      "PostgreSQL transaction failed",
    ),
  );

  coordinator.isInitialized = Result.isSuccess(result);

  if (Result.isFailure(result)) {
    signal.throwIfAborted();
    throw result.failure;
  }

  return result.success.trim();
}

// Resolves when the predecessor finishes; rejects as soon as the signal aborts.
function turn(previous: Promise<void>, signal: AbortSignal) {
  signal.throwIfAborted();
  const { promise, reject, resolve } = Promise.withResolvers<void>();

  const abort = () => {
    reject(signal.reason);
  };

  signal.addEventListener("abort", abort, { once: true });
  void previous.then(() => {
    signal.removeEventListener("abort", abort);
    resolve();
  });
  return promise;
}

export const literal = (value: string) =>
  "convert_from(decode('" +
  Buffer.from(value).toString("hex") +
  "','hex'),'UTF8')";
