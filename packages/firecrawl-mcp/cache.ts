import { createHash } from "node:crypto";

import { isRecord } from "../ts-lib/guards.ts";
import { fromPromise, Result } from "../ts-lib/outcome.ts";
import { compareCodeUnit } from "../ts-lib/strings.ts";
import { work } from "./execution.ts";
import { locks, transaction } from "./postgres.ts";

// Ceiling for the maxAge argument: ~285k years, i.e. "serve regardless of
// age". An entry read under it is pinned until the byte cap sweeps it.
export const CACHE_MAX_AGE_MS = Number.MAX_SAFE_INTEGER;

// Payload bytes across all entries past which the oldest entries go. 1 GiB
// of markdown is years of agent scraping; this only guards a runaway.
export const DEFAULT_BYTE_CAP = 1_073_741_824;
const MAX_ENTRY_BYTES = 8 * 1024 * 1024;

const canonicalJson = (value: unknown): string =>
  JSON.stringify(value, (_key, entry: unknown) =>
    isRecord(entry)
      ? Object.fromEntries(
          Object.entries(entry).toSorted(([left], [right]) =>
            compareCodeUnit(left, right),
          ),
        )
      : entry,
  );

export const cacheKey = (tool: string, request: unknown): string =>
  `v1:${tool}:${createHash("sha256").update(canonicalJson(request)).digest("hex")}`;

const scopeTag = () => process.env["FIRECRAWL_CACHE_SCOPE"] ?? "";

export type Entry = Awaited<ReturnType<typeof cacheRead>>;

export async function cacheRead(key: string, maxAgeMs: number) {
  const scope = scopeTag();

  const rowResult = await fromPromise(
    transaction(async (tx) => {
      const { rows } = await tx.query<{
        created: null | string;
        generation: string;
        payload: Buffer | null;
      }>(
        `
          SELECT
            nextval('mcp_v1.generation')::text AS generation,
            r.created::text AS created,
            r.payload AS payload
          FROM (VALUES (1)) AS seed(n)
          LEFT JOIN mcp_v1.results r
            ON r.scope = session_user::text || ':' || $1
            AND r.key = $2
            AND $3::boolean
        `,
        [scope, key, maxAgeMs > 0],
      );

      return rows[0];
    }, work.getStore()?.signal),
  );

  if (Result.isFailure(rowResult)) return { generation: null, hit: null, key };
  const row = rowResult.success;

  if (!row?.generation || !/^\d+$/.test(row.generation)) {
    return { generation: null, hit: null, key };
  }

  const ageMs = Math.max(0, Date.now() - Number(row.created));

  const hit =
    row.payload !== null &&
    row.created !== null &&
    row.payload.length > 0 &&
    ageMs <= maxAgeMs
      ? { ageMs, payload: row.payload.toString("utf8") }
      : null;

  return { generation: row.generation, hit, key };
}

export async function cacheWrite(
  { generation, key }: Entry,
  payload: string,
  byteCap = DEFAULT_BYTE_CAP,
) {
  if (!generation) return;
  const bytes = Buffer.from(payload, "utf8");
  if (bytes.byteLength > MAX_ENTRY_BYTES) return;
  const scope = scopeTag();

  // Cache availability must not change a successful tool result.
  await fromPromise(
    transaction(async (tx) => {
      await tx.query("SELECT pg_advisory_xact_lock($1)", [locks.cache]);
      await tx.query(
        `
          INSERT INTO mcp_v1.results (scope, key, payload, created, generation)
          VALUES (session_user::text || ':' || $1, $2, $3, $4, $5)
          ON CONFLICT (scope, key) DO UPDATE
            SET payload = excluded.payload,
                created = excluded.created,
                generation = excluded.generation
          WHERE mcp_v1.results.generation < excluded.generation
        `,
        [scope, key, bytes, Date.now(), generation],
      );
      await tx.query(
        `
          DELETE FROM mcp_v1.results
          WHERE (scope, key) IN (
            SELECT scope, key FROM (
              SELECT
                scope,
                key,
                sum(octet_length(payload)) OVER (
                  ORDER BY created DESC, generation DESC
                ) AS bytes
              FROM mcp_v1.results
            ) ranked
            WHERE bytes > $1
          )
        `,
        [byteCap],
      );
    }, work.getStore()?.signal),
  );
}

export const cacheClear = () => {
  const scope = scopeTag();

  return transaction((tx) =>
    tx.query(
      "DELETE FROM mcp_v1.results WHERE scope = session_user::text || ':' || $1",
      [scope],
    ),
  );
};

export const cacheHitNote = (ageMs: number): string =>
  `\n\n[cached ${formatAge(ageMs)} ago; pass maxAge: 0 to revalidate]`;

const formatAge = (ms: number): string => {
  if (ms < 60_000) return `${Math.round(ms / 1000)}s`;
  if (ms < 3_600_000) return `${Math.round(ms / 60_000)}m`;
  if (ms < 86_400_000) return `${Math.round(ms / 3_600_000)}h`;
  return `${Math.round(ms / 86_400_000)}d`;
};
