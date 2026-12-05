// Persistent result cache for the three tools, on node:sqlite (a Node 24
// builtin, so the wrapper stays zero-dependency). Semantics: entries live
// forever — there is no TTL delete. Each call's maxAge decides whether the
// stored payload is served or revalidated (re-fetched, replacing the entry
// under the same key). The only deletions are cacheClear (tests) and the
// byte-cap sweep below, which exists as a disk-safety valve, not retention.
//
// Durability: the file lives on persistent disk (XDG_CACHE_HOME or
// ~/.cache), WAL + busy_timeout let concurrent MCP processes (Cursor plus
// CLI) share it without lock errors, and synchronous=NORMAL survives
// process kills — a lost last write costs one re-fetch, nothing more.
//
// Every failure path disables the cache and lets the call proceed live:
// a broken cache must never break a tool.

import { createHash } from "node:crypto";
import { mkdirSync } from "node:fs";
import { homedir } from "node:os";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";

import { isRecord } from "./guards.ts";

// Ceiling for the maxAge argument: ~285k years, i.e. "serve regardless of
// age". An entry read under it is pinned until the byte cap sweeps it.
export const CACHE_MAX_AGE_MS = Number.MAX_SAFE_INTEGER;

// Payload bytes across all entries past which the oldest entries go. 1 GiB
// of markdown is years of agent scraping; this only guards a runaway.
const BYTE_CAP = 1_073_741_824;

interface CacheRow {
  created: number;
  payload: string;
}

// Module-level singleton in a const object (same shape as listingState in
// search.ts): property mutation is fine where top-level variable
// assignment is not.
const state: {
  database: DatabaseSync | null;
  isUnavailable: boolean;
} = {
  database: null,
  isUnavailable: false,
};

const databasePath = (): string =>
  process.env["FIRECRAWL_CACHE_DB"] ??
  path.join(
    process.env["XDG_CACHE_HOME"] || path.join(homedir(), ".cache"),
    "firecrawl-mcp",
    "cache.db",
  );

const disable = (broken: DatabaseSync | null): void => {
  state.isUnavailable = true;
  state.database = null;

  try {
    broken?.close();
  } catch {
    // Already broken; nothing to clean up.
  }
};

const openDatabase = (): DatabaseSync | null => {
  if (state.isUnavailable) return null;
  if (state.database !== null) return state.database;

  try {
    const databasePath_ = databasePath();
    // 0700: payloads are page content, owner-only by default; the leaf dir
    // also covers the db's -wal/-shm siblings.
    mkdirSync(path.dirname(databasePath_), { mode: 0o700, recursive: true });
    const opened = new DatabaseSync(databasePath_);
    opened.exec(`
      PRAGMA journal_mode = WAL;
      PRAGMA busy_timeout = 2000;
      PRAGMA synchronous = NORMAL;
      CREATE TABLE IF NOT EXISTS cache (
        key TEXT PRIMARY KEY,
        tool TEXT NOT NULL,
        payload TEXT NOT NULL,
        created INTEGER NOT NULL
      );
    `);
    state.database = opened;
    return opened;
  } catch {
    state.isUnavailable = true;
    return null;
  }
};

// The key input is the exact request body (post-normalization), stringified
// with sorted record keys so argument objects that differ only in key order
// share an entry. Array order stays significant: e.g. formats reaches the
// server verbatim. The v1 prefix versions the scheme — a wrapper change
// that alters body semantics bumps it instead of colliding with old rows.
// The sort is code-unit, not localeCompare: the hash must not depend on the
// process's ICU locale, or a locale/env change silently re-keys every entry.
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

// A fresh-enough entry with the hit note appended in place; null when
// absent, stale, or when maxAgeMs disables serving. The note text is built
// here so its format has one source, the call sites.
export function cacheRead(key: string, maxAgeMs: number): null | string {
  const database_ = openDatabase();
  if (database_ === null || maxAgeMs <= 0) return null;

  try {
    const row = database_
      .prepare("SELECT payload, created FROM cache WHERE key = ?")
      .get(key) as CacheRow | undefined;

    if (row === undefined) return null;
    // The wall clock can step back (NTP); a negative age would only garble
    // the note, so clamp at zero.
    const ageMs = Math.max(0, Date.now() - row.created);
    return ageMs <= maxAgeMs ? row.payload + cacheHitNote(ageMs) : null;
  } catch {
    disable(database_);
    return null;
  }
}

export function cacheWrite(key: string, tool: string, payload: string): void {
  const database_ = openDatabase();
  if (database_ === null) return;

  try {
    database_
      .prepare(
        "INSERT OR REPLACE INTO cache (key, tool, payload, created) " +
          "VALUES (?, ?, ?, ?)",
      )
      .run(key, tool, payload, Date.now());
    sweep(database_);
  } catch {
    disable(database_);
  }
}

// Oldest-first deletion until total payload bytes fit under BYTE_CAP.
const sweep = (database_: DatabaseSync): void => {
  const row = database_
    .prepare(
      "SELECT COALESCE(SUM(LENGTH(CAST(payload AS BLOB))), 0) AS bytes " +
        "FROM cache",
    )
    .get() as { bytes: number };
  let excess = row.bytes - BYTE_CAP;
  if (excess <= 0) return;

  const oldest = database_
    .prepare(
      "SELECT key, LENGTH(CAST(payload AS BLOB)) AS bytes FROM cache " +
        "ORDER BY created ASC",
    )
    .all() as { bytes: number; key: string }[];
  const remove = database_.prepare("DELETE FROM cache WHERE key = ?");

  for (const entry of oldest) {
    if (excess <= 0) break;
    remove.run(entry.key);
    excess -= entry.bytes;
  }
};

// Test support: drop every entry and re-enable, so a mid-suite disable or
// leftover rows never leak into the next test.
export const cacheClear = (): void => {
  state.isUnavailable = false;
  const database_ = openDatabase();
  if (database_ === null) return;

  try {
    database_.exec("DELETE FROM cache");
  } catch {
    disable(database_);
  }
};

// Human-readable hit marker cacheRead appends after the payload: the
// payload's own structure (JSON envelopes, markdown) survives for agents
// that parse it.
const cacheHitNote = (ageMs: number): string =>
  `\n\n[cached ${formatAge(ageMs)} ago; pass maxAge: 0 to revalidate]`;

const formatAge = (ms: number): string => {
  if (ms < 60_000) return `${Math.round(ms / 1000)}s`;
  if (ms < 3_600_000) return `${Math.round(ms / 60_000)}m`;
  if (ms < 86_400_000) return `${Math.round(ms / 3_600_000)}h`;
  return `${Math.round(ms / 86_400_000)}d`;
};
