// Idempotent declarative reconciler for Prowlarr and *arr REST APIs.
//
// Entry module for the arr-reconcile wrapper (node <this file>): loads the
// Nix-generated targets JSON and LoadCredential API keys, waits for every
// daemon, then converges each app's profiles, root folders, download clients,
// media management, naming, and indexers, and Prowlarr's applications, proxy,
// and declared indexers to the declared state. Zero npm dependencies: plain
// Node 26 (native type stripping, global fetch), strictest tsc at build,
// node:test suites at check.

import { existsSync, readFileSync, writeFileSync } from "node:fs";

import type { AppTargets, Targets } from "./targets.ts";

import { loadCredentials, mustKey } from "../ts-lib/credentials.ts";
import { asRecords, isRecord } from "../ts-lib/guards.ts";
import { pollUntil } from "../ts-lib/http.ts";
import { errorMessage, fromAsync, Result } from "../ts-lib/outcome.ts";
import { reconcileApp } from "./app.ts";
import { ENABLE_FLAGS, getField, prowlarrHosts } from "./fields.ts";
import { reconcileProwlarr } from "./prowlarr.ts";
import { type Client, ServarrClient, waitReady } from "./servarr.ts";
import { parseTargets } from "./targets.ts";

const findStaleApps = async (
  appEntries: readonly { client: Client; name: string }[],
  prowlarrDomain: string,
): Promise<string[]> => {
  const staleApps: string[] = [];

  for (const { client, name } of appEntries) {
    const indexers = asRecords(await client.req("GET", "indexer"));

    const hasEnabled = indexers.some((indexer) =>
      ENABLE_FLAGS.some((flag) => indexer[flag]),
    );

    const isReferencingDomain = indexers.some((indexer) =>
      String(getField(indexer, "baseUrl") ?? "").includes(prowlarrDomain),
    );

    if (!hasEnabled || isReferencingDomain) staleApps.push(name);
  }

  return staleApps;
};

const observe = async (name: string, client: Client) => {
  const health = await client.req("GET", "health");
  if (!Array.isArray(health)) throw new TypeError("invalid health response");
  console.log(`arr_health_issues{app="${name}"} ${health.length}`);
  if (name === "prowlarr") return;
  const queue = await client.req("GET", "queue?page=1&pageSize=100");

  if (
    !isRecord(queue) ||
    typeof queue["totalRecords"] !== "number" ||
    !Array.isArray(queue["records"])
  ) {
    throw new Error("invalid queue response");
  }

  const ages = asRecords(queue["records"])
    .map((item) => Date.parse(String(item["added"])))
    .filter((age) => Number.isFinite(age));

  console.log(`arr_queue_items{app="${name}"} ${queue["totalRecords"]}`);

  if (ages.length > 0) {
    console.log(
      `arr_queue_sample_oldest_seconds{app="${name}"} ${Math.max(0, (Date.now() - Math.min(...ages)) / 1000)}`,
    );
  }
};

export const verifySync = async (
  syncPath: string | undefined,
  prowlarr: Client,
  appEntries: readonly { client: Client; name: string }[],
  domain: string,
  options: { maxAttempts?: number; pollIntervalMs?: number } = {},
) => {
  const { maxAttempts = 30, pollIntervalMs = 5000 } = options;
  if (!syncPath || !existsSync(syncPath)) return;
  const saved: unknown = JSON.parse(readFileSync(syncPath, "utf8"));

  if (!isRecord(saved) || !Number.isSafeInteger(saved["id"])) {
    throw new Error("invalid sync identity");
  }

  for (let index = 0; index < maxAttempts; index++) {
    const job = await prowlarr.req("GET", "command/" + String(saved["id"]));

    if (!isRecord(job) || job["name"] !== "ApplicationIndexerSync") {
      throw new Error("unknown sync command");
    }

    if (job["status"] === "completed") {
      const stale = await findStaleApps(appEntries, domain);

      if (stale.length > 0) {
        throw new Error("stale downstream: " + stale.join(","));
      }

      return;
    }

    if (!["pending", "queued", "started"].includes(String(job["status"]))) {
      throw new Error("sync failed or aborted");
    }

    await new Promise((resolve) => setTimeout(resolve, pollIntervalMs));
  }

  throw new Error("sync timed out");
};

const limeTorrentsId = (indexers: unknown) => {
  const lt = asRecords(indexers).find((indexer) =>
    [indexer["definitionName"], indexer["name"]].some(
      (field) =>
        typeof field === "string" &&
        field.toLowerCase().includes("limetorrents"),
    ),
  );

  return lt !== undefined &&
    typeof lt["id"] === "number" &&
    Number.isSafeInteger(lt["id"])
    ? lt["id"]
    : null;
};

const triggerSync = async (
  prowlarr: Client,
  syncPath: string | undefined,
  invalidId: () => void,
) => {
  const job = await prowlarr.req("POST", "command", {
    forceSync: true,
    name: "ApplicationIndexerSync",
  });

  if (!syncPath) return;

  if (!isRecord(job) || !Number.isSafeInteger(job["id"])) {
    invalidId();
    return;
  }

  writeFileSync(syncPath, JSON.stringify({ id: job["id"] }), { mode: 0o600 });
};

export interface ReconcileOptions {
  appEntries: readonly {
    client: Client;
    config: AppTargets;
    name: string;
  }[];
  isPreview: boolean;
  keys: Record<string, string>;
  prowlarr: Client;
  prowlarrKey: string;
  readyAuthGraceSec?: number;
  readyPollIntervalMs?: number;
  readyTimeoutSec?: number;
  syncPath?: string;
  targets: Targets;
}

export interface ReconcileSummary {
  failed: ReadonlySet<string>;
  prowlarrChanges: number;
  staleApps: string[];
  total: number;
}

// Lidarr's Kestrel endpoint answers system/status before FluentMigrator and
// ApplicationStartedEvent finish seeding built-in metadata profiles on cold boot.
const waitMetadataTemplates = async (
  name: string,
  client: Client,
  deadlineSec: number,
  intervalMs: number,
): Promise<void> => {
  await pollUntil<undefined>(
    async () => {
      const outcome = await fromAsync(() =>
        client.req("GET", "metadataprofile"),
      );

      if (Result.isFailure(outcome)) {
        return { done: false, reason: errorMessage(outcome.failure) };
      }

      const hasTemplate = asRecords(outcome.success).some(
        (entry) => String(entry["name"] ?? "").toLowerCase() !== "none",
      );

      return hasTemplate
        ? { done: true, value: undefined }
        : { done: false, reason: "no template metadataprofile seeded yet" };
    },
    { deadlineSec, intervalMs, label: `${name} metadataprofile` },
  );
};

export const reconcileAll = async (
  options: ReconcileOptions,
): Promise<ReconcileSummary> => {
  const {
    appEntries,
    isPreview,
    keys,
    prowlarr,
    prowlarrKey,
    readyAuthGraceSec = 30,
    readyPollIntervalMs = 500,
    readyTimeoutSec = isPreview ? 10 : 180,
    syncPath,
    targets,
  } = options;

  prowlarr.preview = isPreview;
  const failed = new Set<string>();

  const fail = (name: string, error?: unknown) => {
    failed.add(name);
    const detail = error === undefined ? "" : `: ${errorMessage(error)}`;
    console.error(`arr-reconcile: failed ${name}${detail}`);
  };

  const attempt = async <T>(
    name: string,
    run: () => Promise<T>,
  ): Promise<Awaited<T> | undefined> => {
    const outcome = await fromAsync(run);
    if (Result.isSuccess(outcome)) return outcome.success;
    fail(name, outcome.failure);
    return undefined;
  };

  const ready = (
    name: string,
    client: Client,
    requiresMetadataTemplate = false,
  ) => {
    client.preview = isPreview;
    return attempt(name, async () => {
      await waitReady({ [name]: client }, readyTimeoutSec, readyAuthGraceSec);

      if (requiresMetadataTemplate) {
        await waitMetadataTemplates(
          name,
          client,
          readyTimeoutSec,
          readyPollIntervalMs,
        );
      }

      return true;
    });
  };

  const pending = appEntries.map(async (entry) => ({
    entry,
    ok: await ready(
      entry.name,
      entry.client,
      entry.config.metadataProfiles?.some(
        (target) => "primaryAlbumTypes" in target,
      ) === true,
    ),
  }));

  const pReady = await ready("prowlarr", prowlarr);

  if (isPreview && pReady) {
    await attempt("prowlarr-health", () => observe("prowlarr", prowlarr));
  }

  const indexers = pReady
    ? ((await attempt("indexer", () => prowlarr.req("GET", "indexer"))) ?? [])
    : [];

  const ltId = limeTorrentsId(indexers);

  const knownHosts = prowlarrHosts(targets.prowlarrUrl, targets.prowlarrDomain);
  let total = 0;

  // Reconcile apps before Prowlarr so normalized *arr indexers match during
  // sync; trigger ApplicationIndexerSync async so remote tracker latency never
  // fails switch.
  const healthy: (typeof appEntries)[number][] = [];
  const staleApps: string[] = [];
  await Promise.all(
    pending.map(async (task) => {
      const { entry, ok } = await task;
      if (!ok) return;
      const { client, config, name } = entry;

      await attempt(name, async () => {
        if (isPreview) {
          await attempt(name + "-health", () => observe(name, client));
        }

        const changes = await reconcileApp(
          client,
          name,
          config,
          targets,
          knownHosts,
          prowlarrKey,
          ltId,
        );

        total += changes;
        staleApps.push(
          ...(await findStaleApps([entry], targets.prowlarrDomain)),
        );
        healthy.push(entry);
        console.log("arr-reconcile:", name, "updates", changes);
      });
    }),
  );

  const active = {
    ...targets,
    apps: Object.fromEntries(healthy.map(({ config, name }) => [name, config])),
  };

  const prowlarrChanges = pReady
    ? ((await attempt("prowlarr", () =>
        reconcileProwlarr(prowlarr, active, keys),
      )) ?? 0)
    : 0;

  // Python-cased booleans: the arr-vm test greps prowlarr_changed=False.
  const prowlarrChanged = prowlarrChanges > 0 ? "True" : "False";
  staleApps.sort((a, b) => (a < b ? -1 : Number(a > b)));

  if (
    !isPreview &&
    !failed.has("prowlarr") &&
    (prowlarrChanges > 0 || staleApps.length > 0)
  ) {
    console.log(
      `arr-reconcile: triggering ApplicationIndexerSync (prowlarr_changed=${prowlarrChanged}, stale_apps=${JSON.stringify(staleApps)})`,
    );

    await triggerSync(prowlarr, syncPath, () => fail("sync-id"));
  }

  if (isPreview) {
    console.log(
      "arr_drift_changes " + String(total + prowlarrChanges + staleApps.length),
    );
    console.log("arr_reconcile_failures " + String(failed.size));
  }

  console.log(
    `arr-reconcile: done (prowlarr_changed=${prowlarrChanged}, app_updates=${total})`,
  );

  return { failed, prowlarrChanges, staleApps, total };
};

export const main = async (): Promise<void> => {
  const [targetsPath, credentialsDirectory, mode] = process.argv.slice(2);
  const isWatch = mode === "--verify-sync";
  const isPreview = mode === "--dry-run" || isWatch;

  if (
    targetsPath === undefined ||
    credentialsDirectory === undefined ||
    (process.argv.length !== 4 && !(isPreview && process.argv.length === 5))
  ) {
    console.error(
      `usage: ${process.argv[1] ?? "arr-reconcile"} <targets.json> <credentials-dir> [--dry-run]`,
    );
    process.exitCode = 2;
    return;
  }

  const directory =
    process.env["ARR_SYNC_DIR"] ?? process.env["STATE_DIRECTORY"];

  const syncPath = directory ? directory + "/sync.json" : undefined;

  const parsed: unknown = JSON.parse(readFileSync(targetsPath, "utf8"));
  const targets = parseTargets(parsed);

  const keys = loadCredentials(credentialsDirectory, [
    "prowlarr",
    ...Object.keys(targets.apps),
  ]);

  const prowlarrKey = mustKey(keys, "prowlarr");
  const prowlarr = new ServarrClient(targets.prowlarrUrl, "v1", prowlarrKey);

  const appEntries = Object.entries(targets.apps).map(([name, config]) => ({
    client: new ServarrClient(
      config.url,
      config.apiVersion,
      mustKey(keys, name),
    ),
    config,
    name,
  }));

  if (isWatch) {
    await verifySync(syncPath, prowlarr, appEntries, targets.prowlarrDomain);
    return;
  }

  const { failed } = await reconcileAll({
    appEntries,
    isPreview,
    keys,
    prowlarr,
    prowlarrKey,
    ...(syncPath !== undefined && { syncPath }),
    targets,
  });

  if (failed.size > 0) process.exitCode = 1;
};

if (import.meta.main) {
  await main();
}
