/// <reference lib="es2024.promise" />
import { createRequire } from "node:module";
import net from "node:net";
import os from "node:os";
import path from "node:path";

import { isNonEmptyString, isRecord } from "../ts-lib/guards.ts";
import {
  fromAsync,
  fromPromise,
  Result,
  withCleanup,
} from "../ts-lib/outcome.ts";

export interface MigrationResult {
  readonly currentVersion: number;
  readonly migrated: boolean;
  readonly previousVersion: number;
}

export interface PostgresOptions {
  readonly database?: string;
  readonly port?: number;
  readonly runtimeRole?: string;
  readonly socket?: string;
  readonly user?: string;
}

export interface QueryResult<R = Record<string, unknown>> {
  readonly rowCount: null | number;
  readonly rows: R[];
}

export interface TxClient {
  query<R extends Record<string, unknown> = Record<string, unknown>>(
    sql: string,
    parameters?: readonly unknown[],
  ): Promise<QueryResult<R>>;
}

interface PgClient extends TxClient {
  processID?: null | number;
  release(destroy?: boolean | Error): void;
  secretKey?: null | number;
}

interface PgPool {
  connect(): Promise<PgClient>;
  end(): Promise<void>;
  on(event: "error", listener: (error: Error) => void): unknown;
}

interface PgPoolOptions {
  allowExitOnIdle?: boolean;
  connectionTimeoutMillis?: number;
  database: string;
  host: string;
  idleTimeoutMillis?: number;
  lock_timeout?: number;
  max?: number;
  port?: number;
  query_timeout?: number;
  statement_timeout?: number;
  user: string;
}

interface PoolState {
  configKey: string;
  login: string;
  pool: PgPool;
  port: number;
  runtimeRole: string;
  schemaVerified: boolean;
  socket: string;
}

const require = createRequire(import.meta.url);

const {
  Pool,
}: { Pool: new (options: PgPoolOptions) => PgPool } = require("pg");

export const SCHEMA_VERSION = 2;

export const locks = {
  cache: 471_101,
  permits: 471_102,
  schema: 471_100,
} as const;

const TRANSACTION_BUDGET_MS = 10_000;
const STATEMENT_TIMEOUT_MS = 3000;
const DEFAULT_POOL_MAX = 4;
const DEFAULT_PORT = 5432;
const DEFAULT_RUNTIME_ROLE = "firecrawl-mcp";
const CANCEL_REQUEST_CODE = 80_877_102;
const SAFE_IDENTIFIER = /^[a-zA-Z_][a-zA-Z0-9_-]{0,62}$/;
const RESET_CODES = new Set(["3F000", "42P01", "57P01", "57P02", "57P03"]);

const state: { current: null | PoolState } = { current: null };

interface RunTransactionOptions {
  readonly isAdmin: boolean;
  readonly options: PostgresOptions;
  readonly shouldEnforceEnvDb: boolean;
  readonly signal?: AbortSignal;
}

export async function closePool(): Promise<void> {
  const current = state.current;
  if (current === null) return;
  state.current = null;
  await fromPromise(current.pool.end());
}

export function resetSchemaCheck(): void {
  if (state.current !== null) state.current.schemaVerified = false;
}

export async function transaction<T>(
  action: (tx: TxClient) => Promise<T>,
  signal?: AbortSignal,
): Promise<T> {
  return await runTransaction(action, {
    isAdmin: false,
    options: {},
    shouldEnforceEnvDb: true,
    ...(signal !== undefined && { signal }),
  });
}

export async function transactionWith<T>(
  action: (tx: TxClient) => Promise<T>,
  options: PostgresOptions,
  signal?: AbortSignal,
): Promise<T> {
  return await runTransaction(action, {
    isAdmin: false,
    options,
    shouldEnforceEnvDb: false,
    ...(signal !== undefined && { signal }),
  });
}

function assertIdentifier(value: string, label: string): string {
  if (!SAFE_IDENTIFIER.test(value)) {
    throw new Error(`Invalid PostgreSQL ${label}: ${value}`);
  }

  return value;
}

async function connectWithAbort(
  pool: PgPool,
  signal: AbortSignal,
): Promise<PgClient> {
  signal.throwIfAborted();
  let isSettled = false;
  const { promise, reject, resolve } = Promise.withResolvers<PgClient>();

  const onAbort = () => {
    if (isSettled) return;
    isSettled = true;
    reject(signal.reason);
  };

  signal.addEventListener("abort", onAbort, { once: true });

  void pool
    .connect()
    .then((client) => {
      signal.removeEventListener("abort", onAbort);

      if (isSettled) {
        client.release(true);
        return;
      }

      isSettled = true;
      resolve(client);
    })
    .catch((error: unknown) => {
      signal.removeEventListener("abort", onAbort);

      if (isSettled) {
        return;
      }

      isSettled = true;
      reject(error instanceof Error ? error : new Error(String(error)));
    });

  return await promise;
}

function isConnectionError(error: unknown): boolean {
  const code = pgErrorCode(error);
  return (
    (code !== null && RESET_CODES.has(code)) ||
    (error instanceof Error &&
      /Connection terminated|ECONNREFUSED|ECONNRESET|ENOENT|Query read timeout/.test(
        error.message,
      ))
  );
}

function pgErrorCode(error: unknown): null | string {
  return isRecord(error) && typeof error["code"] === "string"
    ? error["code"]
    : null;
}

function poolFor(
  options: PostgresOptions = {},
  shouldEnforceEnvironmentDatabase = true,
): PoolState {
  const config = resolveConfig(options, shouldEnforceEnvironmentDatabase);

  const configKey = [
    config.socket,
    config.port,
    config.database,
    config.user,
    config.runtimeRole,
    config.max,
  ].join("\0");

  if (state.current?.configKey === configKey) return state.current;

  if (state.current !== null) {
    const stalePool = state.current.pool;
    state.current = null;
    void stalePool.end();
  }

  const pool = new Pool({
    allowExitOnIdle: true,
    connectionTimeoutMillis: 5000,
    database: config.database,
    host: config.socket,
    idleTimeoutMillis: 30_000,
    lock_timeout: STATEMENT_TIMEOUT_MS,
    max: config.max,
    port: config.port,
    query_timeout: 5000,
    statement_timeout: STATEMENT_TIMEOUT_MS,
    user: config.user,
  });

  const entry: PoolState = {
    configKey,
    login: config.user,
    pool,
    port: config.port,
    runtimeRole: config.runtimeRole,
    schemaVerified: false,
    socket: config.socket,
  };

  pool.on("error", () => {
    entry.schemaVerified = false;
  });

  state.current = entry;
  return entry;
}

function quoteRoleIdentifier(value: string): string {
  return `"${assertIdentifier(value, "runtime role")}"`;
}

function resolveConfig(
  options: PostgresOptions = {},
  shouldEnforceEnvironmentDatabase = true,
) {
  const database = options.database ?? process.env["FIRECRAWL_QUEUE_DB"];
  const socket = options.socket ?? process.env["FIRECRAWL_QUEUE_SOCKET"];

  const user =
    options.user ??
    (process.env["FIRECRAWL_QUEUE_USER"] || os.userInfo().username);

  if (!database || !socket?.startsWith("/") || !isNonEmptyString(user)) {
    throw new Error("PostgreSQL coordinator not configured");
  }

  if (shouldEnforceEnvironmentDatabase && database !== "firecrawl-mcp") {
    throw new Error("PostgreSQL coordinator not configured");
  }

  const runtimeRole = assertIdentifier(
    options.runtimeRole ??
      (process.env["FIRECRAWL_QUEUE_RUNTIME_ROLE"] || DEFAULT_RUNTIME_ROLE),
    "runtime role",
  );

  assertIdentifier(database, "database");
  assertIdentifier(user, "user");

  return {
    database,
    max: resolvePoolMax(),
    port: resolvePort(options.port),
    runtimeRole,
    socket,
    user,
  };
}

function resolvePoolMax(): number {
  const raw = Number(process.env["FIRECRAWL_PG_POOL_MAX"] ?? DEFAULT_POOL_MAX);

  if (!Number.isSafeInteger(raw) || raw < 1 || raw > 16) {
    throw new Error("Invalid PostgreSQL pool size");
  }

  return raw;
}

function resolvePort(override?: number): number {
  const raw =
    override ?? Number(process.env["FIRECRAWL_PG_PORT"] ?? DEFAULT_PORT);

  if (!Number.isSafeInteger(raw) || raw < 1 || raw > 65_535) {
    throw new Error("Invalid PostgreSQL port");
  }

  return raw;
}

async function runTransaction<T>(
  action: (tx: TxClient) => Promise<T>,
  { isAdmin, options, shouldEnforceEnvDb, signal }: RunTransactionOptions,
): Promise<T> {
  const budget = AbortSignal.timeout(TRANSACTION_BUDGET_MS);
  const bound = signal ? AbortSignal.any([signal, budget]) : budget;
  bound.throwIfAborted();

  const poolEntry = poolFor(options, shouldEnforceEnvDb);
  const client = await connectWithAbort(poolEntry.pool, bound);
  let shouldDestroy = false;
  let isCompleted = false;

  const cancelInFlight = () => {
    shouldDestroy = true;

    if (
      typeof client.processID === "number" &&
      typeof client.secretKey === "number"
    ) {
      sendCancelRequest(
        poolEntry.socket,
        poolEntry.port,
        client.processID,
        client.secretKey,
      );
    }
  };

  bound.addEventListener("abort", cancelInFlight, { once: true });

  return await withCleanup(
    async () => {
      const outcome = await fromAsync(async () => {
        await client.query("BEGIN");

        if (!isAdmin && poolEntry.login !== poolEntry.runtimeRole) {
          await client.query(
            `SET LOCAL ROLE ${quoteRoleIdentifier(poolEntry.runtimeRole)}`,
          );
        }

        await client.query("SET LOCAL search_path = pg_catalog, mcp_v1");

        await client.query(
          `SET LOCAL statement_timeout = ${STATEMENT_TIMEOUT_MS}`,
        );
        await client.query(`SET LOCAL lock_timeout = ${STATEMENT_TIMEOUT_MS}`);

        if (!isAdmin && !poolEntry.schemaVerified) {
          await verifySchemaVersion(client);
          poolEntry.schemaVerified = true;
        }

        const value = await action(client);
        bound.throwIfAborted();
        await client.query("COMMIT");
        isCompleted = true;
        return value;
      });

      if (Result.isSuccess(outcome)) return outcome.success;

      if (isConnectionError(outcome.failure)) {
        poolEntry.schemaVerified = false;
        shouldDestroy = true;
      }

      if (bound.aborted) {
        shouldDestroy = true;
        throw bound.reason instanceof Error
          ? bound.reason
          : new Error(String(bound.reason));
      }

      throw outcome.failure;
    },
    async () => {
      bound.removeEventListener("abort", cancelInFlight);

      if (!isCompleted && !shouldDestroy) {
        const rolledBack = await fromPromise(client.query("ROLLBACK"));
        if (Result.isFailure(rolledBack)) shouldDestroy = true;
      }

      client.release(shouldDestroy);
    },
  );
}

function sendCancelRequest(
  socket: string,
  port: number,
  processId: number,
  secretKey: number,
): void {
  const packet = Buffer.alloc(16);
  packet.writeInt32BE(16, 0);
  packet.writeInt32BE(CANCEL_REQUEST_CODE, 4);
  packet.writeInt32BE(processId, 8);
  packet.writeInt32BE(secretKey, 12);

  const stream = net.createConnection(path.join(socket, `.s.PGSQL.${port}`));

  const close = () => {
    stream.destroy();
  };

  stream.on("connect", () => {
    stream.end(packet);
  });
  stream.on("error", close);
  stream.setTimeout(1000, close);
}

async function verifySchemaVersion(client: PgClient): Promise<void> {
  const outcome = await fromPromise(
    client.query<{ version: number }>(
      "SELECT version FROM mcp_v1.schema_version WHERE id",
    ),
  );

  if (Result.isFailure(outcome)) {
    const code = pgErrorCode(outcome.failure);

    if (code === "42P01" || code === "3F000") {
      throw new Error("schema_not_initialized");
    }

    throw outcome.failure;
  }

  const version = outcome.success.rows[0]?.version;
  if (version === undefined) throw new Error("schema_not_initialized");

  if (version !== SCHEMA_VERSION) {
    throw new Error(
      `schema_version_mismatch: expected ${SCHEMA_VERSION}, got ${String(version)}`,
    );
  }
}

const V1_SCHEMA_STATEMENTS = [
  "CREATE SCHEMA IF NOT EXISTS mcp_v1",
  `CREATE TABLE IF NOT EXISTS mcp_v1.results (
    scope text,
    key text,
    payload bytea NOT NULL,
    created bigint NOT NULL,
    generation bigint NOT NULL,
    PRIMARY KEY (scope, key)
  )`,
  "CREATE SEQUENCE IF NOT EXISTS mcp_v1.generation",
  `CREATE TABLE IF NOT EXISTS mcp_v1.permits (
    ticket bigint GENERATED ALWAYS AS IDENTITY,
    id uuid PRIMARY KEY,
    backend text,
    origin text,
    active boolean DEFAULT false,
    expires timestamptz
  )`,
  "CREATE TABLE IF NOT EXISTS mcp_v1.pacing (backend text PRIMARY KEY, ready timestamptz)",
];

const V2_UPGRADE_STATEMENTS = [
  `CREATE TABLE IF NOT EXISTS mcp_v1.schema_version (
    id boolean PRIMARY KEY DEFAULT true CHECK (id),
    version integer NOT NULL CHECK (version >= 1),
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
  )`,
  "CREATE INDEX IF NOT EXISTS idx_results_eviction ON mcp_v1.results (created DESC, generation DESC)",
  "CREATE INDEX IF NOT EXISTS idx_permits_pending ON mcp_v1.permits (backend, ticket) WHERE NOT active",
  `INSERT INTO mcp_v1.schema_version (id, version, updated_at)
   VALUES (true, 2, clock_timestamp())
   ON CONFLICT (id) DO UPDATE
     SET version = excluded.version,
         updated_at = excluded.updated_at`,
];

const V2_DOWNGRADE_STATEMENTS = [
  "DROP INDEX IF EXISTS mcp_v1.idx_permits_pending",
  "DROP INDEX IF EXISTS mcp_v1.idx_results_eviction",
  "DROP TABLE IF EXISTS mcp_v1.schema_version",
];

export async function migrateSchema(
  options: PostgresOptions = {},
): Promise<MigrationResult> {
  const config = resolveConfig(options, options.database === undefined);

  return await runTransaction(
    async (tx) => {
      await tx.query("SELECT pg_advisory_xact_lock($1)", [locks.schema]);
      const previousVersion = await detectSchemaVersion(tx);

      if (previousVersion > SCHEMA_VERSION) {
        throw new Error(
          `schema_version_mismatch: database version ${previousVersion} exceeds supported ${SCHEMA_VERSION}`,
        );
      }

      if (previousVersion < 1) {
        for (const statement of V1_SCHEMA_STATEMENTS) {
          await tx.query(statement);
        }
      }

      if (previousVersion < 2) {
        for (const statement of V2_UPGRADE_STATEMENTS) {
          await tx.query(statement);
        }
      }

      await applyGrants(tx, config.runtimeRole, true);
      resetSchemaCheck();

      return {
        currentVersion: SCHEMA_VERSION,
        migrated: previousVersion !== SCHEMA_VERSION,
        previousVersion,
      };
    },
    {
      isAdmin: true,
      options,
      shouldEnforceEnvDb: options.database === undefined,
    },
  );
}

export async function rollbackSchema(
  targetVersion: number,
  options: PostgresOptions = {},
): Promise<MigrationResult> {
  if (targetVersion !== 1) {
    throw new Error(`Unsupported rollback target version: ${targetVersion}`);
  }

  const config = resolveConfig(options, options.database === undefined);

  return await runTransaction(
    async (tx) => {
      await tx.query("SELECT pg_advisory_xact_lock($1)", [locks.schema]);
      const previousVersion = await detectSchemaVersion(tx);

      if (previousVersion > SCHEMA_VERSION || previousVersion < targetVersion) {
        throw new Error(
          `schema_version_mismatch: cannot roll back from ${previousVersion} to ${targetVersion}`,
        );
      }

      if (previousVersion === 2 && targetVersion === 1) {
        for (const statement of V2_DOWNGRADE_STATEMENTS) {
          await tx.query(statement);
        }
      }

      if (previousVersion >= 1) {
        await applyGrants(tx, config.runtimeRole, false);
      }

      resetSchemaCheck();

      return {
        currentVersion: targetVersion,
        migrated: previousVersion !== targetVersion,
        previousVersion,
      };
    },
    {
      isAdmin: true,
      options,
      shouldEnforceEnvDb: options.database === undefined,
    },
  );
}

async function applyGrants(
  tx: TxClient,
  runtimeRole: string,
  hasVersionTable: boolean,
): Promise<void> {
  const roleExists = await tx.query<{ exists: boolean }>(
    "SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = $1) AS exists",
    [runtimeRole],
  );

  if (!roleExists.rows[0]?.exists) return;
  const quoted = quoteRoleIdentifier(runtimeRole);
  await tx.query("REVOKE ALL ON SCHEMA mcp_v1 FROM PUBLIC");
  await tx.query(`REVOKE ALL ON SCHEMA mcp_v1 FROM ${quoted}`);
  await tx.query(`GRANT USAGE ON SCHEMA mcp_v1 TO ${quoted}`);
  await tx.query("REVOKE ALL ON ALL TABLES IN SCHEMA mcp_v1 FROM PUBLIC");
  await tx.query(`REVOKE ALL ON ALL TABLES IN SCHEMA mcp_v1 FROM ${quoted}`);
  await tx.query(
    `GRANT SELECT, INSERT, UPDATE, DELETE ON mcp_v1.results, mcp_v1.permits, mcp_v1.pacing TO ${quoted}`,
  );

  if (hasVersionTable) {
    await tx.query(`GRANT SELECT ON mcp_v1.schema_version TO ${quoted}`);
  }

  await tx.query("REVOKE ALL ON ALL SEQUENCES IN SCHEMA mcp_v1 FROM PUBLIC");
  await tx.query(`REVOKE ALL ON ALL SEQUENCES IN SCHEMA mcp_v1 FROM ${quoted}`);
  await tx.query(
    `GRANT USAGE, SELECT ON SEQUENCE mcp_v1.generation, mcp_v1.permits_ticket_seq TO ${quoted}`,
  );
}

async function detectSchemaVersion(tx: TxClient): Promise<number> {
  const { rows } = await tx.query<{
    hasResults: null | string;
    hasVersion: null | string;
  }>(
    `SELECT
      to_regclass('mcp_v1.schema_version')::text AS "hasVersion",
      to_regclass('mcp_v1.results')::text AS "hasResults"`,
  );

  const info = rows[0];

  if (info?.hasVersion) {
    const versionRows = await tx.query<{ version: number }>(
      "SELECT version FROM mcp_v1.schema_version WHERE id",
    );

    const recorded = versionRows.rows[0]?.version;
    if (recorded !== undefined) return recorded;
  }

  return info?.hasResults ? 1 : 0;
}
