// Isolated Harmonia SQLite DB and GC root helpers.
//
// Computes transitive closures directly via a recursive CTE on the host Nix
// SQLite database (read-only), avoiding nix-store subprocesses and nix-daemon
// privileges, then updates Harmonia's private DB in place inside one atomic
// transaction (journal_mode=DELETE keeps read-only Harmonia readers safe on
// the same inode).
//
// GC root updates are split into `ensureGcRoots` (additive) and `pruneGcRoots`
// (removal) so publishers enforce the crash-safe order:
//   create GC roots -> sync db.sqlite -> atomic ledger rename -> prune old roots.

import {
  chmodSync,
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readlinkSync,
  symlinkSync,
  unlinkSync,
} from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";

import { compareCodeUnit } from "./common.ts";
import { fromThrowable, withSyncCleanup } from "./outcome.ts";

export interface CacheSyncStats {
  refs: number;
  roots: number;
  valid_paths: number;
}

interface DerivationOutputRow {
  drv: number;
  id: string;
  path: string;
}

interface ReferenceRow {
  reference: number;
  referrer: number;
}

interface ValidPathRow {
  ca: null | string;
  deriver: null | string;
  hash: string;
  id: number;
  narSize: null | number;
  path: string;
  registrationTime: number;
  sigs: null | string;
  ultimate: null | number;
}

const CACHE_SCHEMA_SQL = `
  PRAGMA journal_mode = DELETE;
  PRAGMA busy_timeout = 5000;
  PRAGMA foreign_keys = OFF;
  CREATE TABLE IF NOT EXISTS ValidPaths (
    id               integer primary key autoincrement not null,
    path             text unique not null,
    hash             text not null,
    registrationTime integer not null,
    deriver          text,
    narSize          integer,
    ultimate         integer,
    sigs             text,
    ca               text
  );
  CREATE TABLE IF NOT EXISTS Refs (
    referrer  integer not null,
    reference integer not null,
    primary key (referrer, reference)
  );
  CREATE INDEX IF NOT EXISTS IndexReference on Refs(reference);
  CREATE TABLE IF NOT EXISTS DerivationOutputs (
    drv  integer not null,
    id   text not null,
    path text not null,
    primary key (drv, id)
  );
  CREATE INDEX IF NOT EXISTS IndexDerivationOutputs on DerivationOutputs(path);
`;

const desiredRootLinks = (
  rootPaths: ReadonlySet<string>,
): Map<string, string> => {
  const desired = new Map<string, string>();

  for (const rootPath of [...rootPaths].toSorted(compareCodeUnit)) {
    if (existsSync(rootPath)) desired.set(path.basename(rootPath), rootPath);
  }

  return desired;
};

// Additive only: creates missing or mismatched GC root symlinks without
// deleting any existing roots (safe before syncing db.sqlite and ledger.json).
export const ensureGcRoots = (
  gcRootsDirectory: string,
  rootPaths: ReadonlySet<string>,
): number => {
  mkdirSync(gcRootsDirectory, { recursive: true });
  const desired = desiredRootLinks(rootPaths);

  for (const [name, target] of desired) {
    const linkPath = path.join(gcRootsDirectory, name);

    // Link absent or mismatched; recreate below.
    const linkCheck = fromThrowable(() => {
      const stat = lstatSync(linkPath);

      if (stat.isSymbolicLink() && readlinkSync(linkPath) === target) {
        return true;
      }

      unlinkSync(linkPath);
      return false;
    });

    if (!linkCheck.ok || !linkCheck.value) symlinkSync(target, linkPath);
  }

  return desired.size;
};

// Removes GC root symlinks not present in the retained root set.
export const pruneGcRoots = (
  gcRootsDirectory: string,
  rootPaths: ReadonlySet<string>,
): number => {
  if (!existsSync(gcRootsDirectory)) return 0;

  const desired = desiredRootLinks(rootPaths);
  let removed = 0;

  for (const name of readdirSync(gcRootsDirectory)) {
    if (desired.has(name)) {
      continue;
    }

    unlinkSync(path.join(gcRootsDirectory, name));
    removed += 1;
  }

  return removed;
};

// Checks which candidate store paths are both registered in host ValidPaths
// and currently present on disk.
export const queryValidStorePaths = (
  hostDatabasePath: string,
  candidatePaths: Iterable<string>,
): Set<string> => {
  const uniqueCandidates = [...new Set(candidatePaths)].filter((candidate) =>
    existsSync(candidate),
  );

  if (uniqueCandidates.length === 0) return new Set();

  const source = new DatabaseSync(hostDatabasePath, { readOnly: true });

  return withSyncCleanup(
    () => {
      source.exec("PRAGMA busy_timeout = 5000");
      source.exec(
        "CREATE TEMP TABLE IF NOT EXISTS _check (path TEXT PRIMARY KEY); DELETE FROM _check;",
      );

      const insertCandidate = source.prepare(
        "INSERT OR IGNORE INTO _check(path) VALUES (?)",
      );

      for (const candidate of uniqueCandidates) insertCandidate.run(candidate);

      const rows = source
        .prepare(
          "SELECT v.path FROM ValidPaths v INNER JOIN _check c ON v.path = c.path",
        )
        .all() as { path: string }[];

      return new Set(rows.map((row) => row.path));
    },
    () => {
      source.close();
    },
  );
};

export const initEmptyCacheDatabase = (cacheDatabasePath: string): void => {
  mkdirSync(path.dirname(cacheDatabasePath), { recursive: true });
  const database = new DatabaseSync(cacheDatabasePath);

  withSyncCleanup(
    () => {
      database.exec(CACHE_SCHEMA_SQL);
    },
    () => {
      database.close();
    },
  );

  chmodSync(cacheDatabasePath, 0o644);
};

const writeCacheTables = (
  target: DatabaseSync,
  validRows: readonly ValidPathRow[],
  referenceRows: readonly ReferenceRow[],
  derivationOutputRows: readonly DerivationOutputRow[],
): void => {
  const insertValid = target.prepare(
    "INSERT INTO ValidPaths " +
      "(id, path, hash, registrationTime, deriver, narSize, ultimate, sigs, ca) " +
      "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
  );

  const insertReference = target.prepare(
    "INSERT INTO Refs (referrer, reference) VALUES (?, ?)",
  );

  const insertDerivationOutput = target.prepare(
    "INSERT INTO DerivationOutputs (drv, id, path) VALUES (?, ?, ?)",
  );

  target.exec("BEGIN IMMEDIATE");

  const commitOutcome = fromThrowable(() => {
    target.exec(
      "DELETE FROM DerivationOutputs; DELETE FROM Refs; DELETE FROM ValidPaths;",
    );

    for (const row of validRows) {
      insertValid.run(
        row.id,
        row.path,
        row.hash,
        row.registrationTime,
        row.deriver,
        row.narSize,
        row.ultimate,
        row.sigs,
        row.ca,
      );
    }

    for (const row of referenceRows) {
      insertReference.run(row.referrer, row.reference);
    }

    for (const row of derivationOutputRows) {
      insertDerivationOutput.run(row.drv, row.id, row.path);
    }

    target.exec("COMMIT");
  });

  if (commitOutcome.ok) {
    return;
  }

  fromThrowable(() => {
    target.exec("ROLLBACK");
  });
  throw commitOutcome.error;
};

export const syncIsolatedCacheDatabase = (
  hostDatabasePath: string,
  cacheDatabasePath: string,
  rootPaths: ReadonlySet<string>,
): CacheSyncStats => {
  mkdirSync(path.dirname(cacheDatabasePath), { recursive: true });

  const existingRoots = [...rootPaths]
    .toSorted(compareCodeUnit)
    .filter((rootPath) => existsSync(rootPath));

  const source = new DatabaseSync(hostDatabasePath, { readOnly: true });
  const target = new DatabaseSync(cacheDatabasePath);

  return withSyncCleanup(
    () => {
      source.exec("PRAGMA busy_timeout = 5000");
      target.exec(CACHE_SCHEMA_SQL);

      source.exec(
        "CREATE TEMP TABLE IF NOT EXISTS _roots (path TEXT PRIMARY KEY); DELETE FROM _roots;",
      );

      const insertRoot = source.prepare(
        "INSERT OR IGNORE INTO _roots(path) VALUES (?)",
      );

      for (const rootPath of existingRoots) insertRoot.run(rootPath);

      source.exec(`
        CREATE TEMP TABLE IF NOT EXISTS _closure (id INTEGER PRIMARY KEY);
        DELETE FROM _closure;
        INSERT OR IGNORE INTO _closure(id)
        WITH RECURSIVE closure(id) AS (
          SELECT v.id FROM ValidPaths v INNER JOIN _roots r ON v.path = r.path
          UNION
          SELECT rf.reference FROM Refs rf INNER JOIN closure c ON rf.referrer = c.id
        )
        SELECT id FROM closure;
      `);

      const validRows = source
        .prepare(
          "SELECT v.id, v.path, v.hash, v.registrationTime, v.deriver, " +
            "v.narSize, v.ultimate, v.sigs, v.ca " +
            "FROM ValidPaths v INNER JOIN _closure c ON v.id = c.id",
        )
        .all() as unknown as ValidPathRow[];

      const referenceRows = source
        .prepare(
          "SELECT r.referrer, r.reference FROM Refs r " +
            "INNER JOIN _closure c1 ON r.referrer = c1.id " +
            "INNER JOIN _closure c2 ON r.reference = c2.id",
        )
        .all() as unknown as ReferenceRow[];

      const derivationOutputRows = source
        .prepare(
          "SELECT d.drv, d.id, d.path FROM DerivationOutputs d " +
            "INNER JOIN _closure c ON d.drv = c.id",
        )
        .all() as unknown as DerivationOutputRow[];

      writeCacheTables(target, validRows, referenceRows, derivationOutputRows);
      chmodSync(cacheDatabasePath, 0o644);

      return {
        refs: referenceRows.length,
        roots: existingRoots.length,
        valid_paths: validRows.length,
      };
    },
    () => {
      target.close();
      source.close();
    },
  );
};
