import { createHash } from "node:crypto";

import { work } from "./execution.ts";
import { isRecord } from "./guards.ts";
import { fromPromise } from "./outcome.ts";
import { literal, transaction } from "./postgres.ts";

// Ceiling for the maxAge argument: ~285k years, i.e. "serve regardless of
// age". An entry read under it is pinned until the byte cap sweeps it.
export const CACHE_MAX_AGE_MS = Number.MAX_SAFE_INTEGER;

// Payload bytes across all entries past which the oldest entries go. 1 GiB
// of markdown is years of agent scraping; this only guards a runaway.
const BYTE_CAP = 1_073_741_824;

const compareCodeUnit = (left: string, right: string): number => {
  if (left < right) return -1;
  if (left > right) return 1;

  return 0;
};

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

const scope =
  "session_user::text || ':' || " +
  literal(process.env["FIRECRAWL_CACHE_SCOPE"] ?? "");

export type Entry = Awaited<ReturnType<typeof cacheRead>>;

export async function cacheRead(key: string, maxAgeMs: number) {
  const rowResult = await fromPromise(
    transaction(
      `
      SELECT nextval('mcp_v1.generation'), created, encode(payload,'hex')
      FROM (VALUES(1)) AS seed(n) LEFT JOIN results ON scope=${scope}
        AND key=${literal(key)} AND ${maxAgeMs > 0};
    `,
      work.getStore()?.signal,
    ),
  );

  if (!rowResult.ok) return { generation: null, hit: null, key };

  const [generation, created, hex] = rowResult.value.split("|", 3);

  if (!generation || !/^\d+$/.test(generation)) {
    return { generation: null, hit: null, key };
  }

  const ageMs = Math.max(0, Date.now() - Number(created));

  const hit =
    hex && ageMs <= maxAgeMs
      ? { ageMs, payload: Buffer.from(hex, "hex").toString() }
      : null;

  return { generation, hit, key };
}

export async function cacheWrite({ generation, key }: Entry, payload: string) {
  if (!generation || Buffer.byteLength(payload) > 8 * 1024 * 1024) return;

  // Cache availability must not change a successful tool result.
  await fromPromise(
    transaction(
      `
    SELECT pg_advisory_xact_lock(471101);
    INSERT INTO results VALUES (${scope},${literal(key)},
      decode('${Buffer.from(payload).toString("hex")}','hex'),${Date.now()},${generation})
    ON CONFLICT(scope,key) DO UPDATE SET payload=excluded.payload,
      created=excluded.created,generation=excluded.generation
    WHERE results.generation < excluded.generation;
    DELETE FROM results WHERE (scope,key) IN (
      SELECT scope,key FROM (
        SELECT scope,key,sum(octet_length(payload)) OVER (ORDER BY created DESC,generation DESC) AS bytes
        FROM results
      ) ranked WHERE bytes > ${BYTE_CAP}
    );
    `,
      work.getStore()?.signal,
    ),
  );
}

export const cacheClear = () =>
  transaction(`DELETE FROM results WHERE scope=${scope};`);

export const cacheHitNote = (ageMs: number): string =>
  `\n\n[cached ${formatAge(ageMs)} ago; pass maxAge: 0 to revalidate]`;

const formatAge = (ms: number): string => {
  if (ms < 60_000) return `${Math.round(ms / 1000)}s`;
  if (ms < 3_600_000) return `${Math.round(ms / 60_000)}m`;
  if (ms < 86_400_000) return `${Math.round(ms / 3_600_000)}h`;
  return `${Math.round(ms / 86_400_000)}d`;
};
