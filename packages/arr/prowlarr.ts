// Prowlarr declarative reconciliation: FlareSolverr proxy + tag, downstream
// *arr application registrations (with duplicate pruning and domain-leak
// warnings), and declared public/custom indexers.

import type { ProwlarrIndexerTarget, Targets } from "./reconcile.ts";

import { mustKey } from "./credentials.ts";
import { capitalize, getField, setFields } from "./fields.ts";
import { isRecord } from "./guards.ts";
import {
  asRecords,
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

const withTag = (item: Record<string, unknown>, tagId: number): number[] => {
  const current = Array.isArray(item["tags"])
    ? item["tags"].filter((value): value is number => typeof value === "number")
    : [];
  return current.includes(tagId) ? current : [...current, tagId];
};

const doesMatchIndexerTarget = (
  item: Record<string, unknown>,
  target: ProwlarrIndexerTarget,
): boolean => {
  const implementation = implementationOf(item);
  const targetImplementation = target.implementation.toLowerCase();

  return targetImplementation === "cardigann"
    ? implementation === "cardigann" &&
        String(item["definitionName"] ?? "").toLowerCase() ===
          target.definitionName?.toLowerCase()
    : implementation === targetImplementation;
};

const reconcileProwlarrApps = async (
  prowlarr: Client,
  targets: Targets,
  keys: Record<string, string>,
): Promise<number> => {
  let changes = 0;
  const existingApps = asRecords(await prowlarr.req("GET", "applications"));

  for (const [name, config] of Object.entries(targets.apps)) {
    const duplicates = existingApps.filter(
      (app) => implementationOf(app) === name,
    );

    for (const extra of duplicates.slice(1)) {
      console.log(
        `arr-reconcile: removing duplicate Prowlarr app id=${String(extra["id"])} name=${String(extra["name"] ?? "")} impl=${String(extra["implementation"] ?? "")}`,
      );
      await prowlarr.req("DELETE", `applications/${String(extra["id"])}`);
      changes += 1;
    }

    const apiKey = mustKey(keys, name);
    changes += await upsert(
      prowlarr,
      "applications",
      (app) => implementationOf(app) === name,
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

const reconcileIndexers = async (
  prowlarr: Client,
  indexerTargets: readonly ProwlarrIndexerTarget[],
  flareTagId: number,
): Promise<number> => {
  const appProfiles = asRecords(await prowlarr.req("GET", "appprofile"));
  const appProfile =
    appProfiles.find((profile) => profile["name"] === "Standard") ??
    appProfiles[0];

  if (appProfile === undefined) {
    throw new Error("missing Prowlarr app profile");
  }

  const profileId = Number(appProfile["id"]);
  const existing = asRecords(await prowlarr.req("GET", "indexer"));
  let schemas: Record<string, unknown>[] | undefined;
  let changes = 0;

  for (const target of indexerTargets) {
    const stale = existing.find(
      (indexer) =>
        indexer["name"] === target.name &&
        !doesMatchIndexerTarget(indexer, target),
    );

    if (stale !== undefined) {
      await prowlarr.req("DELETE", `indexer/${String(stale["id"])}`);
    }

    const current = existing.find((indexer) =>
      doesMatchIndexerTarget(indexer, target),
    );
    let schema: Record<string, unknown> | undefined;

    if (current === undefined) {
      schemas ??= asRecords(await prowlarr.req("GET", "indexer/schema"));
      schema = schemas.find((entry) => doesMatchIndexerTarget(entry, target));

      if (schema === undefined) {
        const identifier = target.definitionName ?? target.implementation;

        if (target.required) {
          throw new Error(
            `indexer schema missing for ${target.name} (${identifier})`,
          );
        }

        console.log(
          `arr-reconcile: skipping indexer ${target.name} (${identifier}): schema unavailable`,
        );
        continue;
      }
    }

    changes += await upsertRecord(
      prowlarr,
      "indexer",
      current,
      schema,
      (item) => ({
        ...item,
        appProfileId: item["appProfileId"] || profileId,
        enable: true,
        name: target.name,
        ...(target.flaresolverr && { tags: withTag(item, flareTagId) }),
      }),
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
  await upsert(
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
    flareTagId,
  );
  return appChanges + indexerChanges;
};
