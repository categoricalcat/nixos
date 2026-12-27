// Idempotent declarative reconciler for Prowlarr and *arr REST APIs.
//
// Entry module for the arr-reconcile wrapper (node <this file>): loads the
// Nix-generated targets JSON and LoadCredential API keys, waits for every
// daemon, then converges each app's root folders, download clients, and
// indexers, and Prowlarr's applications, proxy, and Torrent-Indexer BR to
// the declared state. Zero npm dependencies: plain Node 26 (native type
// stripping, global fetch), strictest tsc at build, node:test suites at
// check.

import { readFileSync } from "node:fs";

import { reconcileApp } from "./app.ts";
import { loadCredentials, mustKey } from "./credentials.ts";
import { ENABLE_FLAGS, getField, prowlarrHosts } from "./fields.ts";
import { isRecord } from "./guards.ts";
import { reconcileProwlarr } from "./prowlarr.ts";
import { asRecords, type Client, ServarrClient, waitReady } from "./servarr.ts";

export interface AppTargets {
  apiVersion: string;
  category?: string;
  categoryField?: string;
  mediaManagement?: Record<string, unknown>;
  naming?: Record<string, unknown>;
  rootFolder: string;
  url: string;
}

export interface Targets {
  apps: Record<string, AppTargets>;
  flaresolverrUrl: string;
  prowlarrDomain: string;
  prowlarrUrl: string;
  qbittorrent: {
    host: string;
    port: number;
    urlBase: string;
    useSsl: boolean;
  };
  torrentIndexer: {
    definitionName: string;
    name: string;
  };
}

const requireString = (
  record: Record<string, unknown>,
  key: string,
  context: string,
  isEmptyAllowed = false,
): string => {
  const value = record[key];

  if (typeof value !== "string" || (!isEmptyAllowed && value === "")) {
    throw new Error(`invalid ${context}.${key}: expected string`);
  }

  return value;
};

const requirePort = (
  record: Record<string, unknown>,
  key: string,
  context: string,
): number => {
  const value = record[key];

  if (
    typeof value !== "number" ||
    !Number.isSafeInteger(value) ||
    value < 1 ||
    value > 65_535
  ) {
    throw new Error(`invalid ${context}.${key}: expected TCP port`);
  }

  return value;
};

const parseAppTarget = (name: string, value: unknown): AppTargets => {
  const context = `apps.${name}`;

  if (!isRecord(value)) {
    throw new Error(`invalid ${context}: expected object`);
  }

  const apiVersion = requireString(value, "apiVersion", context);
  const rootFolder = requireString(value, "rootFolder", context);
  const url = requireString(value, "url", context);
  const category = value["category"];
  const categoryField = value["categoryField"];

  if ((category === undefined) !== (categoryField === undefined)) {
    throw new Error(
      `invalid ${context}: category and categoryField must both be set or both omitted`,
    );
  }

  if (
    category !== undefined &&
    (typeof category !== "string" ||
      category === "" ||
      typeof categoryField !== "string" ||
      categoryField === "")
  ) {
    throw new Error(
      `invalid ${context}: category and categoryField must be non-empty strings`,
    );
  }

  const mediaManagement = value["mediaManagement"];

  if (mediaManagement !== undefined && !isRecord(mediaManagement)) {
    throw new Error(`invalid ${context}.mediaManagement: expected object`);
  }

  const naming = value["naming"];

  if (naming !== undefined && !isRecord(naming)) {
    throw new Error(`invalid ${context}.naming: expected object`);
  }

  return {
    apiVersion,
    ...(typeof category === "string" && { category }),
    ...(typeof categoryField === "string" && { categoryField }),
    ...(mediaManagement !== undefined && { mediaManagement }),
    ...(naming !== undefined && { naming }),
    rootFolder,
    url,
  };
};

export const parseTargets = (value: unknown): Targets => {
  if (!isRecord(value)) {
    throw new Error("invalid reconcile targets: expected object");
  }

  const rawApps = value["apps"];

  if (!isRecord(rawApps) || Object.keys(rawApps).length === 0) {
    throw new Error("invalid reconcile targets: missing apps");
  }

  const apps: Record<string, AppTargets> = {};

  for (const [name, entry] of Object.entries(rawApps)) {
    apps[name] = parseAppTarget(name, entry);
  }

  const rawQbt = value["qbittorrent"];

  if (!isRecord(rawQbt) || typeof rawQbt["useSsl"] !== "boolean") {
    throw new Error("invalid reconcile targets: invalid qbittorrent");
  }

  const rawTi = value["torrentIndexer"];

  if (!isRecord(rawTi)) {
    throw new Error("invalid reconcile targets: invalid torrentIndexer");
  }

  return {
    apps,
    flaresolverrUrl: requireString(value, "flaresolverrUrl", "targets"),
    prowlarrDomain: requireString(value, "prowlarrDomain", "targets"),
    prowlarrUrl: requireString(value, "prowlarrUrl", "targets"),
    qbittorrent: {
      host: requireString(rawQbt, "host", "qbittorrent"),
      port: requirePort(rawQbt, "port", "qbittorrent"),
      urlBase: requireString(rawQbt, "urlBase", "qbittorrent", true),
      useSsl: rawQbt["useSsl"],
    },
    torrentIndexer: {
      definitionName: requireString(rawTi, "definitionName", "torrentIndexer"),
      name: requireString(rawTi, "name", "torrentIndexer"),
    },
  };
};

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

export const main = async (): Promise<void> => {
  const [targetsPath, credentialsDirectory] = process.argv.slice(2);

  if (
    targetsPath === undefined ||
    credentialsDirectory === undefined ||
    process.argv.length !== 4
  ) {
    console.error(
      `usage: ${process.argv[1] ?? "arr-reconcile"} <targets.json> <credentials-dir>`,
    );
    process.exitCode = 2;
    return;
  }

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

  await waitReady({
    prowlarr,
    ...Object.fromEntries(appEntries.map(({ client, name }) => [name, client])),
  });

  const lt = asRecords(await prowlarr.req("GET", "indexer")).find((indexer) =>
    String(indexer["definitionName"] || indexer["name"] || "")
      .toLowerCase()
      .includes("limetorrents"),
  );
  const ltId =
    lt !== undefined &&
    typeof lt["id"] === "number" &&
    Number.isSafeInteger(lt["id"])
      ? lt["id"]
      : null;
  const knownHosts = prowlarrHosts(targets.prowlarrUrl, targets.prowlarrDomain);
  let total = 0;

  // Reconcile apps before Prowlarr so normalized *arr indexers match during
  // sync; trigger ApplicationIndexerSync async so remote tracker latency never
  // fails switch.
  for (const { client, config, name } of appEntries) {
    total += await reconcileApp(
      client,
      name,
      config,
      targets,
      knownHosts,
      prowlarrKey,
      ltId,
    );
  }

  const prowlarrChanges = await reconcileProwlarr(prowlarr, targets, keys);
  // Python-cased booleans: the arr-vm test greps prowlarr_changed=False.
  const prowlarrChanged = prowlarrChanges > 0 ? "True" : "False";
  const staleApps = await findStaleApps(appEntries, targets.prowlarrDomain);

  if (prowlarrChanges > 0 || staleApps.length > 0) {
    console.log(
      `arr-reconcile: triggering ApplicationIndexerSync (prowlarr_changed=${prowlarrChanged}, stale_apps=${JSON.stringify(staleApps)})`,
    );
    await prowlarr.req("POST", "command", {
      forceSync: true,
      name: "ApplicationIndexerSync",
    });
  }

  console.log(
    `arr-reconcile: done (prowlarr_changed=${prowlarrChanged}, app_updates=${total})`,
  );
};

if (import.meta.main) {
  await main();
}
