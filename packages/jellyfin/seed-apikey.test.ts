import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import test from "node:test";

import { withSyncCleanup } from "../ts-lib/outcome.ts";
import { seedApiKey } from "./seed-apikey.ts";

test("seedApiKey handles missing DB, missing table, create, idempotent rerun, and rotation", () => {
  const temporaryDirectory = mkdtempSync(
    path.join(os.tmpdir(), "jellyfin-seed-"),
  );

  withSyncCleanup(
    () => {
      const databasePath = path.join(temporaryDirectory, "jellyfin.db");
      assert.equal(seedApiKey(databasePath, "token-one"), "missing-db");

      const database = new DatabaseSync(databasePath);
      database.close();
      assert.equal(seedApiKey(databasePath, "token-one"), "missing-table");

      const init = new DatabaseSync(databasePath);
      init.exec(`
        CREATE TABLE ApiKeys (
          Id INTEGER PRIMARY KEY AUTOINCREMENT,
          DateCreated TEXT NOT NULL,
          DateLastActivity TEXT NOT NULL,
          Name TEXT NOT NULL,
          AccessToken TEXT NOT NULL
        );
        INSERT INTO ApiKeys (DateCreated, DateLastActivity, Name, AccessToken)
        VALUES ('2026-01-01 00:00:00', '2026-01-01 00:00:00', 'other-app', 'keep-me');
      `);
      init.close();

      assert.equal(seedApiKey(databasePath, "token-one"), "created");
      assert.equal(seedApiKey(databasePath, "token-one"), "unchanged");

      // Sequence invariant: repeated rotations always converge in 1 step and
      // preserve unrelated ApiKeys rows untouched.
      let previous = "token-one";

      for (let step = 0; step < 50; step += 1) {
        const nextToken =
          step % 3 === 0 ? previous : `rotated-token-${String(step)}`;

        const expected = nextToken === previous ? "unchanged" : "updated";
        assert.equal(seedApiKey(databasePath, nextToken), expected);
        assert.equal(seedApiKey(databasePath, nextToken), "unchanged");
        previous = nextToken;
      }

      const verify = new DatabaseSync(databasePath);

      const rows = verify
        .prepare("SELECT Name, AccessToken FROM ApiKeys ORDER BY Name")
        .all();

      verify.close();

      assert.deepEqual(
        rows.map((row) => ({
          AccessToken: row["AccessToken"],
          Name: row["Name"],
        })),
        [
          { AccessToken: previous, Name: "jellyfin-reconcile" },
          { AccessToken: "keep-me", Name: "other-app" },
        ],
      );
    },
    () => {
      rmSync(temporaryDirectory, { force: true, recursive: true });
    },
  );
});
