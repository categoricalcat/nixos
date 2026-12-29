import assert from "node:assert/strict";
import {
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { test } from "node:test";

import { withSyncCleanup } from "../ts-lib/outcome.ts";
import {
  ensureGcRoots,
  initEmptyCacheDatabase,
  pruneGcRoots,
  queryValidStorePaths,
  syncIsolatedCacheDatabase,
} from "./cache.ts";

const seedHostDatabase = (
  hostDatabasePath: string,
  paths: { bot: string; ci: string; dep: string; transitive: string },
): void => {
  const database = new DatabaseSync(hostDatabasePath);

  withSyncCleanup(
    () => {
      database.exec(`
        CREATE TABLE ValidPaths (
          id integer primary key autoincrement not null,
          path text unique not null, hash text not null,
          registrationTime integer not null, deriver text,
          narSize integer, ultimate integer, sigs text, ca text
        );
        CREATE TABLE Refs (
          referrer integer not null, reference integer not null,
          primary key (referrer, reference)
        );
        CREATE TABLE DerivationOutputs (
          drv integer not null, id text not null, path text not null,
          primary key (drv, id)
        );
      `);

      const insertPath = database.prepare(
        "INSERT INTO ValidPaths (id, path, hash, registrationTime, narSize) VALUES (?, ?, ?, ?, ?)",
      );

      insertPath.run(1, paths.ci, "sha256:00", 1, 10);
      insertPath.run(2, paths.dep, "sha256:11", 1, 10);
      insertPath.run(3, paths.transitive, "sha256:22", 1, 10);
      insertPath.run(4, paths.bot, "sha256:33", 1, 10);

      const insertReference = database.prepare(
        "INSERT INTO Refs (referrer, reference) VALUES (?, ?)",
      );

      insertReference.run(1, 2);
      insertReference.run(2, 3);
      // Unrelated bot path references shared dep, must never pull bot into CI DB.
      insertReference.run(4, 2);
    },
    () => {
      database.close();
    },
  );
};

test("syncIsolatedCacheDatabase computes transitive closure, excludes unrelated paths, and splits additive/prune GC roots", () => {
  const root = mkdtempSync(path.join(tmpdir(), "ci-bridge-cache-"));

  withSyncCleanup(
    () => {
      const store = path.join(root, "store");
      mkdirSync(store);

      const paths = {
        bot: path.join(store, "dddd-bot-only"),
        ci: path.join(store, "aaaa-ci"),
        dep: path.join(store, "bbbb-dep"),
        transitive: path.join(store, "cccc-transitive"),
      };

      for (const filePath of Object.values(paths)) writeFileSync(filePath, "x");

      const hostDatabasePath = path.join(root, "host.sqlite");
      const cacheDatabasePath = path.join(root, "cache.sqlite");
      const gcRootsDirectory = path.join(root, "gcroots");
      seedHostDatabase(hostDatabasePath, paths);

      const valid = queryValidStorePaths(hostDatabasePath, [
        paths.ci,
        path.join(store, "missing-path"),
      ]);

      assert.deepEqual(valid, new Set([paths.ci]));

      const addedRoots = ensureGcRoots(gcRootsDirectory, new Set([paths.ci]));
      assert.equal(addedRoots, 1);

      const stats = syncIsolatedCacheDatabase(
        hostDatabasePath,
        cacheDatabasePath,
        new Set([paths.ci]),
      );

      assert.deepEqual(stats, { refs: 2, roots: 1, valid_paths: 3 });
      assert.equal(statSync(cacheDatabasePath).mode & 0o777, 0o644);

      const check = new DatabaseSync(cacheDatabasePath, { readOnly: true });

      withSyncCleanup(
        () => {
          const validRows = check
            .prepare("SELECT path FROM ValidPaths")
            .all() as { path: string }[];

          const indexed = new Set<string>();
          for (const row of validRows) indexed.add(row.path);

          assert.deepEqual(
            indexed,
            new Set([paths.ci, paths.dep, paths.transitive]),
          );
          assert.ok(!indexed.has(paths.bot));

          const gcRootLink = path.join(
            gcRootsDirectory,
            path.basename(paths.ci),
          );

          assert.ok(lstatSync(gcRootLink).isSymbolicLink());

          // Additive ensureGcRoots with empty set keeps existing root until pruneGcRoots runs.
          assert.equal(ensureGcRoots(gcRootsDirectory, new Set()), 0);
          assert.ok(lstatSync(gcRootLink).isSymbolicLink());

          // Sync empty set, then prune -> old root removed only at the final step.
          const prunedStats = syncIsolatedCacheDatabase(
            hostDatabasePath,
            cacheDatabasePath,
            new Set(),
          );

          assert.deepEqual(prunedStats, { refs: 0, roots: 0, valid_paths: 0 });
          assert.equal(pruneGcRoots(gcRootsDirectory, new Set()), 1);
          assert.deepEqual(readdirSync(gcRootsDirectory), []);

          const count = (
            check.prepare("SELECT count(*) AS n FROM ValidPaths").get() as {
              n: number;
            }
          ).n;

          assert.equal(count, 0);
        },
        () => {
          check.close();
        },
      );
    },
    () => {
      rmSync(root, { force: true, recursive: true });
    },
  );
});

test("initEmptyCacheDatabase creates a world-readable empty Nix store schema", () => {
  const root = mkdtempSync(path.join(tmpdir(), "ci-bridge-init-"));

  withSyncCleanup(
    () => {
      const cacheDatabasePath = path.join(root, "nested", "db.sqlite");
      initEmptyCacheDatabase(cacheDatabasePath);
      assert.equal(statSync(cacheDatabasePath).mode & 0o777, 0o644);

      const check = new DatabaseSync(cacheDatabasePath, { readOnly: true });

      const tableRows = withSyncCleanup(
        () =>
          check
            .prepare(
              "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name",
            )
            .all() as { name: string }[],
        () => {
          check.close();
        },
      );

      const tables = new Set(tableRows.map((row) => row.name));
      assert.ok(tables.has("ValidPaths"));
      assert.ok(tables.has("Refs"));
      assert.ok(tables.has("DerivationOutputs"));
    },
    () => {
      rmSync(root, { force: true, recursive: true });
    },
  );
});
