// Isolated Harmonia SQLite DB and GC roots reconciler for retained Hydra closures.
//
// Computes transitive closures directly via a recursive CTE on the host Nix
// SQLite database (read-only), avoiding nix-store subprocesses and nix-daemon
// privileges, then updates Harmonia's private DB in place inside one atomic
// transaction (journal_mode=DELETE keeps read-only Harmonia readers safe on
// the same inode).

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

import {
  compareCodeUnit,
  extractOutputs,
  fetchEvaluationBuilds,
  fetchJobsetEvaluations,
  type HydraBuild,
  trimTrailingSlash,
} from "./hydra.ts";

export interface CacheSyncOptions {
  cacheDatabasePath: string;
  gcRootsDirectory: string;
  hostDatabasePath: string;
  hydraUrl: string;
  jobsets: readonly string[];
  keepNumber: number;
  project: string;
}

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

const reconcileGcRoots = (
  gcRootsDirectory: string,
  rootPaths: ReadonlySet<string>,
): number => {
  mkdirSync(gcRootsDirectory, { recursive: true });
  const desired = new Map<string, string>();

  for (const rootPath of [...rootPaths].toSorted(compareCodeUnit)) {
    if (existsSync(rootPath)) desired.set(path.basename(rootPath), rootPath);
  }

  for (const name of readdirSync(gcRootsDirectory)) {
    if (!desired.has(name)) unlinkSync(path.join(gcRootsDirectory, name));
  }

  for (const [name, target] of desired) {
    const linkPath = path.join(gcRootsDirectory, name);
    let isNeedsCreate = true;

    try {
      const stat = lstatSync(linkPath);

      if (stat.isSymbolicLink() && readlinkSync(linkPath) === target) {
        isNeedsCreate = false;
      } else {
        unlinkSync(linkPath);
      }
    } catch {
      // Link absent; create below.
    }

    if (isNeedsCreate) symlinkSync(target, linkPath);
  }

  return desired.size;
};

export const initEmptyCacheDatabase = (cacheDatabasePath: string): void => {
  mkdirSync(path.dirname(cacheDatabasePath), { recursive: true });
  const database = new DatabaseSync(cacheDatabasePath);

  try {
    database.exec(CACHE_SCHEMA_SQL);
  } finally {
    database.close();
  }

  chmodSync(cacheDatabasePath, 0o644);
};

export const syncIsolatedCacheDatabase = (
  hostDatabasePath: string,
  cacheDatabasePath: string,
  gcRootsDirectory: string,
  rootPaths: ReadonlySet<string>,
): CacheSyncStats => {
  const rootsCount = reconcileGcRoots(gcRootsDirectory, rootPaths);
  mkdirSync(path.dirname(cacheDatabasePath), { recursive: true });

  const source = new DatabaseSync(hostDatabasePath, { readOnly: true });
  const target = new DatabaseSync(cacheDatabasePath);

  try {
    source.exec("PRAGMA busy_timeout = 5000");
    target.exec(CACHE_SCHEMA_SQL);

    // Compute exact transitive closure of existing roots inside SQLite.
    source.exec(
      "CREATE TEMP TABLE IF NOT EXISTS _roots (path TEXT PRIMARY KEY); DELETE FROM _roots;",
    );
    const insertRoot = source.prepare(
      "INSERT OR IGNORE INTO _roots(path) VALUES (?)",
    );

    for (const rootPath of [...rootPaths].toSorted(compareCodeUnit)) {
      if (existsSync(rootPath)) insertRoot.run(rootPath);
    }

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

    try {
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
    } catch (error) {
      target.exec("ROLLBACK");
      throw error;
    }

    chmodSync(cacheDatabasePath, 0o644);

    return {
      refs: referenceRows.length,
      roots: rootsCount,
      valid_paths: validRows.length,
    };
  } finally {
    target.close();
    source.close();
  }
};

const collectBuildRoots = (
  builds: readonly HydraBuild[],
  rootPaths: Set<string>,
): void => {
  for (const build of builds) {
    if (build.finished !== 1 || build.buildstatus !== 0) continue;

    if (typeof build.drvpath === "string" && existsSync(build.drvpath)) {
      rootPaths.add(build.drvpath);
    }

    const outputPaths = Object.values(extractOutputs(build));

    for (const outputPath of outputPaths) {
      if (existsSync(outputPath)) rootPaths.add(outputPath);
    }
  }
};

export const syncCache = async (
  options: CacheSyncOptions,
): Promise<CacheSyncStats> => {
  const hydraBase = trimTrailingSlash(options.hydraUrl);
  const rootPaths = new Set<string>();

  for (const jobset of options.jobsets) {
    const evaluations = await fetchJobsetEvaluations(
      hydraBase,
      options.project,
      jobset,
    );

    for (const evaluation of evaluations.slice(0, options.keepNumber)) {
      const builds = await fetchEvaluationBuilds(hydraBase, evaluation.id);
      collectBuildRoots(builds, rootPaths);
    }
  }

  return syncIsolatedCacheDatabase(
    options.hostDatabasePath,
    options.cacheDatabasePath,
    options.gcRootsDirectory,
    rootPaths,
  );
};
