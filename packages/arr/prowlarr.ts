// Prowlarr declarative reconciliation: FlareSolverr proxy + tag, downstream
// *arr application registrations (with instance preservation and domain-leak
// warnings), and declared public/local/custom indexers (plus explicit pruning
// of removed/broken definitions).

import type { ProwlarrIndexerTarget, Targets } from "./targets.ts";

import { mustKey } from "../ts-lib/credentials.ts";
import { asRecords, isRecord } from "../ts-lib/guards.ts";
import { stripTrailingSlashes } from "../ts-lib/strings.ts";
import { capitalize, getField, setFields } from "./fields.ts";
import {
  type Client,
  implementationOf,
  upsert,
  upsertRecord,
} from "./servarr.ts";

const FLARESOLVERR_TAG = "flaresolverr";

const ensureTag = async (prowlarr: Client, label: string): Promise<number> => {
  const existing = asRecords(await prowlarr.req("GET", "tag")).find(
    (tag) => String(tag["label"] ?? "").toLowerCase() === label,
  );

  if (existing !== undefined && typeof existing["id"] === "number") {
    return existing["id"];
  }

  const created = await prowlarr.req("POST", "tag", { label });

  if (!isRecord(created) || typeof created["id"] !== "number") {
    throw new Error(`failed to create Prowlarr tag ${label}`);
  }

  return created["id"];
};

export const withTag = (
  item: Record<string, unknown>,
  tagId: number,
): number[] => {
  const current = Array.isArray(item["tags"])
    ? item["tags"].filter((value): value is number => typeof value === "number")
    : [];

  const unique = [...new Set(current)];
  return unique.includes(tagId) ? unique : [...unique, tagId];
};

const normalizedBaseUrl = (value: unknown): string | undefined =>
  typeof value === "string" && value.trim() !== ""
    ? stripTrailingSlashes(value.trim()).toLowerCase()
    : undefined;

export const indexerIdentityKey = (target: ProwlarrIndexerTarget): string => {
  const impl = target.implementation.toLowerCase();

  if (impl === "cardigann") {
    return `cardigann:${(target.definitionName ?? "").toLowerCase()}`;
  }

  const baseUrl = normalizedBaseUrl(target.fields?.["baseUrl"]);
  return baseUrl === undefined ? impl : `${impl}:${baseUrl}`;
};

const doesMatchIndexerTarget = (
  item: Record<string, unknown>,
  target: ProwlarrIndexerTarget,
): boolean => {
  const implementation = implementationOf(item);
  const targetImplementation = target.implementation.toLowerCase();
  if (implementation !== targetImplementation) return false;

  if (targetImplementation === "cardigann") {
    return (
      String(item["definitionName"] ?? "").toLowerCase() ===
      target.definitionName?.toLowerCase()
    );
  }

  const targetBaseUrl = normalizedBaseUrl(target.fields?.["baseUrl"]);
  return (
    targetBaseUrl === undefined ||
    normalizedBaseUrl(getField(item, "baseUrl")) === targetBaseUrl
  );
};

const doesMatchIndexerSchema = (
  schema: Record<string, unknown>,
  target: ProwlarrIndexerTarget,
): boolean => {
  return target.schemaName === undefined
    ? doesMatchIndexerTarget(schema, target)
    : implementationOf(schema) === target.implementation.toLowerCase() &&
        String(schema["name"] ?? "").toLowerCase() ===
          target.schemaName.toLowerCase();
};

const resolveIndexerSchema = async (
  prowlarr: Client,
  target: ProwlarrIndexerTarget,
  cache: { schemas?: Record<string, unknown>[] },
): Promise<Record<string, unknown> | undefined> => {
  cache.schemas ??= asRecords(await prowlarr.req("GET", "indexer/schema"));

  const schema = cache.schemas.find((entry) =>
    doesMatchIndexerSchema(entry, target),
  );

  if (schema !== undefined) return schema;

  const identifier =
    target.definitionName ?? target.schemaName ?? target.implementation;

  if (target.required) {
    throw new Error(
      `indexer schema missing for ${target.name} (${identifier})`,
    );
  }

  console.log(
    `arr-reconcile: skipping indexer ${target.name} (${identifier}): schema unavailable`,
  );
  return undefined;
};

const pruneRemovedIndexers = async (
  prowlarr: Client,
  existing: Record<string, unknown>[],
  removedIdentifiers: readonly string[],
): Promise<{ changes: number; remaining: Record<string, unknown>[] }> => {
  if (removedIdentifiers.length === 0) {
    return { changes: 0, remaining: existing };
  }

  const removed = new Set(removedIdentifiers.map((id) => id.toLowerCase()));
  const remaining: Record<string, unknown>[] = [];
  let changes = 0;

  for (const indexer of existing) {
    const definition = String(indexer["definitionName"] ?? "").toLowerCase();
    const impl = implementationOf(indexer);
    const identifier = definition || impl;

    if (!removed.has(identifier)) {
      remaining.push(indexer);
      continue;
    }

    console.log(
      `arr-reconcile: pruning removed Prowlarr indexer id=${String(indexer["id"])} name=${String(indexer["name"] ?? "")} def=${identifier}`,
    );
    await prowlarr.req("DELETE", `indexer/${String(indexer["id"])}`);
    changes += 1;
  }

  return { changes, remaining };
};

const pruneRemovedApps = async (
  prowlarr: Client,
  existing: Record<string, unknown>[],
  removedApps: readonly string[],
  prowlarrUrl: string,
): Promise<number> => {
  if (removedApps.length === 0) return 0;
  const targetUrl = normalizedBaseUrl(prowlarrUrl);
  let changes = 0;

  for (const name of removedApps) {
    const lower = name.toLowerCase();

    const matches = existing.filter(
      (app) =>
        implementationOf(app) === lower &&
        app["name"] === capitalize(lower) &&
        normalizedBaseUrl(getField(app, "prowlarrUrl")) === targetUrl,
    );

    for (const app of matches) {
      console.log(
        `arr-reconcile: pruning removed Prowlarr app id=${String(app["id"])} name=${String(app["name"] ?? "")}`,
      );
      await prowlarr.req("DELETE", `applications/${String(app["id"])}`);
      changes += 1;
    }
  }

  return changes;
};

const reconcileProwlarrApps = async (
  prowlarr: Client,
  targets: Targets,
  keys: Record<string, string>,
): Promise<number> => {
  const existingApps = asRecords(await prowlarr.req("GET", "applications"));

  let changes = await pruneRemovedApps(
    prowlarr,
    existingApps,
    targets.removedProwlarrApps ?? [],
    targets.prowlarrUrl,
  );

  for (const [name, config] of Object.entries(targets.apps)) {
    // Only the canonical registration at the declared endpoint belongs to us.
    const isManaged = (app: Record<string, unknown>) =>
      implementationOf(app) === name && app["name"] === capitalize(name);

    const matches = existingApps.filter((app) => isManaged(app));

    if (
      matches.length > 1 ||
      matches.some((app) => getField(app, "baseUrl") !== config.url)
    ) {
      throw new Error("ambiguous Prowlarr registration: " + name);
    }

    const apiKey = mustKey(keys, name);
    changes += await upsert(
      prowlarr,
      "applications",
      isManaged,
      (item, isCreating) =>
        setFields(
          {
            ...item,
            ...(isCreating && { name: capitalize(name) }),
            syncLevel: "fullSync",
          },
          {
            apiKey,
            baseUrl: config.url,
            prowlarrUrl: targets.prowlarrUrl,
          },
          isCreating,
        ),
      name,
      true,
    );
  }

  const allApps = asRecords(await prowlarr.req("GET", "applications"));

  for (const app of allApps) {
    const prowlarrUrl = String(getField(app, "prowlarrUrl") ?? "");

    if (prowlarrUrl.includes(targets.prowlarrDomain)) {
      console.log(
        `arr-reconcile: warning Prowlarr app still references ${targets.prowlarrDomain}: id=${String(app["id"])} name=${String(app["name"] ?? "")} impl=${String(app["implementation"] ?? "")} prowlarrUrl=${prowlarrUrl}`,
      );
    }
  }

  return changes;
};

const resolveAppProfileId = async (prowlarr: Client): Promise<number> => {
  const appProfiles = asRecords(await prowlarr.req("GET", "appprofile"));

  const appProfile =
    appProfiles.find((profile) => profile["name"] === "Standard") ??
    appProfiles[0];

  if (appProfile === undefined) {
    throw new Error("missing Prowlarr app profile");
  }

  return Number(appProfile["id"]);
};

const reconcileIndexers = async (
  prowlarr: Client,
  indexerTargets: readonly ProwlarrIndexerTarget[],
  removedIdentifiers: readonly string[],
  flareTagId: number,
): Promise<number> => {
  const profileId = await resolveAppProfileId(prowlarr);

  const pruned = await pruneRemovedIndexers(
    prowlarr,
    asRecords(await prowlarr.req("GET", "indexer")),
    removedIdentifiers,
  );

  let existing = pruned.remaining;
  let changes = pruned.changes;
  const schemaCache: { schemas?: Record<string, unknown>[] } = {};

  for (const target of indexerTargets) {
    const stale = existing.find(
      (indexer) =>
        String(indexer["name"] ?? "").toLowerCase() ===
          target.name.toLowerCase() && !doesMatchIndexerTarget(indexer, target),
    );

    if (stale !== undefined) {
      await prowlarr.req("DELETE", `indexer/${String(stale["id"])}`);
      existing = existing.filter((entry) => entry["id"] !== stale["id"]);
      changes += 1;
    }

    const current = existing.find((indexer) =>
      doesMatchIndexerTarget(indexer, target),
    );

    const schema =
      current === undefined
        ? await resolveIndexerSchema(prowlarr, target, schemaCache)
        : undefined;

    if (current === undefined && schema === undefined) continue;

    changes += await upsertRecord(
      prowlarr,
      "indexer",
      current,
      schema,
      (item, isCreating) => {
        const base: Record<string, unknown> = {
          ...item,
          appProfileId: item["appProfileId"] || profileId,
          enable: true,
          name: target.name,
          ...(target.flaresolverr && { tags: withTag(item, flareTagId) }),
        };

        return target.fields === undefined
          ? base
          : setFields(base, target.fields, isCreating);
      },
      false,
    );
  }

  return changes;
};

export const reconcileProwlarr = async (
  prowlarr: Client,
  targets: Targets,
  keys: Record<string, string>,
): Promise<number> => {
  const flareTagId = await ensureTag(prowlarr, FLARESOLVERR_TAG);

  const proxyChanges = await upsert(
    prowlarr,
    "indexerproxy",
    (proxy) => implementationOf(proxy) === "flaresolverr",
    (item, isCreating) =>
      setFields(
        {
          ...item,
          ...(isCreating && { name: "FlareSolverr" }),
          tags: withTag(item, flareTagId),
        },
        { host: targets.flaresolverrUrl },
        isCreating,
      ),
    "FlareSolverr",
    false,
  );

  const appChanges = await reconcileProwlarrApps(prowlarr, targets, keys);

  const indexerChanges = await reconcileIndexers(
    prowlarr,
    targets.prowlarrIndexers,
    targets.removedProwlarrIndexers ?? [],
    flareTagId,
  );

  return proxyChanges + appChanges + indexerChanges;
};
