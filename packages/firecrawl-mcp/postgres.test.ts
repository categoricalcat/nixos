import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { after, test } from "node:test";

import { fromPromise, Result, withCleanup } from "../ts-lib/outcome.ts";
import {
  closePool,
  locks,
  migrateSchema,
  resetSchemaCheck,
  rollbackSchema,
  SCHEMA_VERSION,
  transaction,
  transactionWith,
} from "./postgres.ts";

interface RawPgClient {
  connect(): Promise<void>;
  end(): Promise<void>;
  query(sql: string, parameters?: readonly unknown[]): Promise<unknown>;
}

const require = createRequire(import.meta.url);

const {
  Client,
}: {
  Client: new (options: {
    database: string;
    host: string;
    user: string;
  }) => RawPgClient;
} = require("pg");

const ADMIN_USER = process.env["FIRECRAWL_PG_TEST_ADMIN"] || "postgres";

async function createTestDatabase(name: string) {
  await withRawClient("postgres", ADMIN_USER, async (client) => {
    await client.query(`DROP DATABASE IF EXISTS "${name}" WITH (FORCE)`);
    await client.query(`CREATE DATABASE "${name}" OWNER "firecrawl-mcp-owner"`);
  });
}

async function dropTestDatabase(name: string) {
  await closePool();
  await withRawClient("postgres", ADMIN_USER, async (client) => {
    await client.query(`DROP DATABASE IF EXISTS "${name}" WITH (FORCE)`);
  });
}

async function withRawClient<T>(
  database: string,
  user: string,
  function_: (client: RawPgClient) => Promise<T>,
): Promise<T> {
  const client = new Client({
    database,
    host: process.env["FIRECRAWL_QUEUE_SOCKET"] ?? "",
    user,
  });

  await client.connect();
  return await withCleanup(
    async () => await function_(client),
    async () => {
      await client.end();
    },
  );
}

after(async () => {
  await closePool();
});

test("a cancelled transaction waiting on an advisory lock never runs and does not stall its successor", async () => {
  const order: string[] = [];
  const lockHeld = Promise.withResolvers<void>();

  const stalled = (async () => {
    await transaction(async (tx) => {
      await tx.query("SELECT pg_advisory_xact_lock($1)", [locks.permits]);
      lockHeld.resolve();
      await tx.query("SELECT pg_sleep(0.6)");
    });
    order.push("stalled");
  })();

  await lockHeld.promise;

  const cancelled = (async () => {
    const outcome = await fromPromise(
      transaction(async (tx) => {
        await tx.query("SELECT pg_advisory_xact_lock($1)", [locks.permits]);
        await tx.query(
          "INSERT INTO mcp_v1.pacing (backend, ready) VALUES ('cancelled', now())",
        );
      }, AbortSignal.timeout(100)),
    );

    if (Result.isFailure(outcome)) order.push("cancelled");
    return outcome;
  })();

  await withCleanup(
    async () => {
      const outcome = await cancelled;
      assert.equal(Result.isSuccess(outcome), false);

      if (Result.isFailure(outcome)) {
        assert.ok(
          outcome.failure instanceof DOMException &&
            outcome.failure.name === "TimeoutError",
          String(outcome.failure),
        );
      }

      const count = await transaction(async (tx) => {
        const { rows } = await tx.query<{ count: string }>(
          "SELECT count(*)::text AS count FROM mcp_v1.pacing WHERE backend = 'cancelled'",
        );

        return rows[0]?.count;
      });

      assert.equal(count, "0");
      await stalled;
      assert.deepEqual(order, ["cancelled", "stalled"]);
    },
    async () => {
      await transaction((tx) =>
        tx.query("DELETE FROM mcp_v1.pacing WHERE backend = 'cancelled'"),
      );
    },
  );
});

test("runtime privileges drop superuser yi to DML-only firecrawl-mcp while preserving session_user", async () => {
  const runtimeInfo = await transaction(async (tx) => {
    const { rows } = await tx.query<{ current: string; session: string }>(
      "SELECT session_user::text AS session, current_user::text AS current",
    );

    return rows[0];
  });

  assert.deepEqual(runtimeInfo, {
    current: "firecrawl-mcp",
    session: "firecrawl-mcp",
  });

  await assert.rejects(
    transaction((tx) => tx.query("CREATE TABLE mcp_v1.evil (id int)")),
    /permission denied/,
  );

  await assert.rejects(
    transaction((tx) =>
      tx.query("UPDATE mcp_v1.schema_version SET version = 99"),
    ),
    /permission denied/,
  );

  const yiInfo = await transactionWith(
    async (tx) => {
      const { rows } = await tx.query<{ current: string; session: string }>(
        "SELECT session_user::text AS session, current_user::text AS current",
      );

      return rows[0];
    },
    {
      database: "firecrawl-mcp",
      runtimeRole: "firecrawl-mcp",
      user: "yi",
    },
  );

  assert.deepEqual(yiInfo, { current: "firecrawl-mcp", session: "yi" });

  await assert.rejects(
    transactionWith((tx) => tx.query("CREATE TABLE mcp_v1.evil_yi (id int)"), {
      database: "firecrawl-mcp",
      runtimeRole: "firecrawl-mcp",
      user: "yi",
    }),
    /permission denied/,
  );
});

test("fresh creation, repeat migration, upgrade from v1, competing startups, mismatch, and rollback", async () => {
  const freshDatabase = "mcp_test_fresh";
  const upgradeDatabase = "mcp_test_upgrade";
  const competeDatabase = "mcp_test_compete";

  await createTestDatabase(freshDatabase);
  await createTestDatabase(upgradeDatabase);
  await createTestDatabase(competeDatabase);

  await withCleanup(
    async () => {
      // Unmigrated database fails closed when runtime connects without DDL.
      await assert.rejects(
        transactionWith((tx) => tx.query("SELECT 1"), {
          database: freshDatabase,
          runtimeRole: "firecrawl-mcp",
          user: "firecrawl-mcp",
        }),
        /schema_not_initialized/,
      );

      // Fresh creation + repeat migration idempotency.
      const first = await migrateSchema({
        database: freshDatabase,
        runtimeRole: "firecrawl-mcp",
        user: "firecrawl-mcp-owner",
      });

      assert.deepEqual(first, {
        currentVersion: SCHEMA_VERSION,
        migrated: true,
        previousVersion: 0,
      });

      const repeat = await migrateSchema({
        database: freshDatabase,
        runtimeRole: "firecrawl-mcp",
        user: "firecrawl-mcp-owner",
      });

      assert.deepEqual(repeat, {
        currentVersion: SCHEMA_VERSION,
        migrated: false,
        previousVersion: SCHEMA_VERSION,
      });

      // Upgrade from pre-versioned v1 schema preserves existing rows.
      await withRawClient(
        upgradeDatabase,
        "firecrawl-mcp-owner",
        async (client) => {
          await client.query("CREATE SCHEMA mcp_v1");
          await client.query(
            `CREATE TABLE mcp_v1.results (
            scope text,
            key text,
            payload bytea NOT NULL,
            created bigint NOT NULL,
            generation bigint NOT NULL,
            PRIMARY KEY (scope, key)
          )`,
          );
          await client.query("CREATE SEQUENCE mcp_v1.generation");
          await client.query(
            `CREATE TABLE mcp_v1.permits (
            ticket bigint GENERATED ALWAYS AS IDENTITY,
            id uuid PRIMARY KEY,
            backend text,
            origin text,
            active boolean DEFAULT false,
            expires timestamptz
          )`,
          );
          await client.query(
            "CREATE TABLE mcp_v1.pacing (backend text PRIMARY KEY, ready timestamptz)",
          );
          await client.query(
            "INSERT INTO mcp_v1.results VALUES ('yi:old', 'k', $1, 100, 1)",
            [Buffer.from("legacy-data")],
          );
        },
      );

      const upgraded = await migrateSchema({
        database: upgradeDatabase,
        runtimeRole: "firecrawl-mcp",
        user: "firecrawl-mcp-owner",
      });

      assert.deepEqual(upgraded, {
        currentVersion: SCHEMA_VERSION,
        migrated: true,
        previousVersion: 1,
      });

      const preserved = await transactionWith(
        async (tx) => {
          const { rows } = await tx.query<{ payload: Buffer }>(
            "SELECT payload FROM mcp_v1.results WHERE scope = 'yi:old' AND key = 'k'",
          );

          return rows[0]?.payload.toString("utf8");
        },
        {
          database: upgradeDatabase,
          runtimeRole: "firecrawl-mcp",
          user: "firecrawl-mcp",
        },
      );

      assert.equal(preserved, "legacy-data");

      // Competing concurrent startups converge cleanly via advisory lock.
      await closePool();

      const results = await Promise.all(
        Array.from({ length: 5 }, () =>
          migrateSchema({
            database: competeDatabase,
            runtimeRole: "firecrawl-mcp",
            user: "firecrawl-mcp-owner",
          }),
        ),
      );

      assert.equal(results.filter((entry) => entry.migrated).length, 1);
      assert.equal(
        results.every((entry) => entry.currentVersion === SCHEMA_VERSION),
        true,
      );

      // Rollback 2 -> 1 causes v2 runtime to fail closed, then re-upgrade 1 -> 2 recovers.
      const rolled = await rollbackSchema(1, {
        database: freshDatabase,
        runtimeRole: "firecrawl-mcp",
        user: "firecrawl-mcp-owner",
      });

      assert.deepEqual(rolled, {
        currentVersion: 1,
        migrated: true,
        previousVersion: SCHEMA_VERSION,
      });

      resetSchemaCheck();

      await assert.rejects(
        transactionWith((tx) => tx.query("SELECT 1"), {
          database: freshDatabase,
          runtimeRole: "firecrawl-mcp",
          user: "firecrawl-mcp",
        }),
        /schema_not_initialized/,
      );

      const recovered = await migrateSchema({
        database: freshDatabase,
        runtimeRole: "firecrawl-mcp",
        user: "firecrawl-mcp-owner",
      });

      assert.equal(recovered.previousVersion, 1);
      assert.equal(recovered.currentVersion, SCHEMA_VERSION);

      // Schema version > supported fails closed in both migrateSchema and runtime.
      await withRawClient(
        freshDatabase,
        "firecrawl-mcp-owner",
        async (client) => {
          await client.query("UPDATE mcp_v1.schema_version SET version = 99");
        },
      );

      await assert.rejects(
        migrateSchema({
          database: freshDatabase,
          runtimeRole: "firecrawl-mcp",
          user: "firecrawl-mcp-owner",
        }),
        /schema_version_mismatch/,
      );

      resetSchemaCheck();

      await assert.rejects(
        transactionWith((tx) => tx.query("SELECT 1"), {
          database: freshDatabase,
          runtimeRole: "firecrawl-mcp",
          user: "firecrawl-mcp",
        }),
        /schema_version_mismatch/,
      );
    },
    async () => {
      await dropTestDatabase(freshDatabase);
      await dropTestDatabase(upgradeDatabase);
      await dropTestDatabase(competeDatabase);
    },
  );
});
