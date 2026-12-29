// Parameterized SQLite ApiKeys upsert for jellyfin.service preStart.
// Runs as User=jellyfin with systemd LoadCredential so no root privileges or
// post-start restarts are needed once jellyfin.db exists.

import { existsSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";

import { usage } from "../ts-lib/cli.ts";
import { readSecretFile } from "../ts-lib/credentials.ts";
import { fromThrowable, Result, withSyncCleanup } from "../ts-lib/outcome.ts";

export type SeedResult =
  "created" | "missing-db" | "missing-table" | "unchanged" | "updated";

const utcSqlTimestamp = (): string =>
  new Date().toISOString().replace("T", " ").slice(0, 19);

export const seedApiKey = (
  databasePath: string,
  token: string,
  appName = "jellyfin-reconcile",
): SeedResult => {
  if (!existsSync(databasePath)) return "missing-db";
  const database = new DatabaseSync(databasePath);

  return withSyncCleanup(
    (): SeedResult => {
      const table = database
        .prepare(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'ApiKeys'",
        )
        .get();

      if (table === undefined) return "missing-table";

      const existing = database
        .prepare("SELECT AccessToken FROM ApiKeys WHERE Name = ?")
        .all(appName);

      if (existing.length === 1 && existing[0]?.["AccessToken"] === token) {
        return "unchanged";
      }

      const now = utcSqlTimestamp();
      database.exec("BEGIN IMMEDIATE");

      const transaction = fromThrowable(() => {
        database.prepare("DELETE FROM ApiKeys WHERE Name = ?").run(appName);
        database
          .prepare(
            "INSERT INTO ApiKeys (AccessToken, Name, DateCreated, DateLastActivity) VALUES (?, ?, ?, ?)",
          )
          .run(token, appName, now, now);
        database.exec("COMMIT");
      });

      if (Result.isFailure(transaction)) {
        fromThrowable(() => {
          database.exec("ROLLBACK");
        });
        throw transaction.failure;
      }

      return existing.length === 0 ? "created" : "updated";
    },
    () => {
      database.close();
    },
  );
};

export const main = (): void => {
  const [databasePath, keyFilePath, appName = "jellyfin-reconcile"] =
    process.argv.slice(2);

  if (
    databasePath === undefined ||
    keyFilePath === undefined ||
    process.argv.length < 4 ||
    process.argv.length > 5
  ) {
    usage(
      `usage: ${process.argv[1] ?? "jellyfin-seed-apikey"} <jellyfin.db> <api-key-file> [app-name]`,
    );
    return;
  }

  const token = readSecretFile(keyFilePath);
  const result = seedApiKey(databasePath, token, appName);
  console.log(`jellyfin-seed-apikey: ${result} (app=${appName})`);
};

if (import.meta.main) {
  main();
}
