// Prowlarr declarative reconciliation: FlareSolverr proxy, downstream *arr
// application registrations (with duplicate pruning and domain-leak warnings),
// and the custom Cardigann Torrent-Indexer BR entry.

import type { Targets } from "./reconcile.ts";

import { mustKey } from "./credentials.ts";
import { capitalize, getField, setFields } from "./fields.ts";
import { asRecords, type Client, implementationOf, upsert } from "./servarr.ts";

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

const reconcileTorrentIndexer = async (
  prowlarr: Client,
  torrentIndexer: Targets["torrentIndexer"],
): Promise<number> => {
  const appProfiles = asRecords(await prowlarr.req("GET", "appprofile"));
  const appProfile =
    appProfiles.find((profile) => profile["name"] === "Standard") ??
    appProfiles[0];

  if (appProfile === undefined) {
    throw new Error("missing Prowlarr app profile");
  }

  const profileId = Number(appProfile["id"]);
  const stale = asRecords(await prowlarr.req("GET", "indexer")).find(
    (indexer) =>
      indexer["name"] === torrentIndexer.name &&
      implementationOf(indexer) !== "cardigann",
  );

  if (stale !== undefined) {
    await prowlarr.req("DELETE", `indexer/${String(stale["id"])}`);
  }

  const definitionName = torrentIndexer.definitionName.toLowerCase();
  return await upsert(
    prowlarr,
    "indexer",
    (indexer) =>
      (implementationOf(indexer) === "cardigann" &&
        String(indexer["definitionName"] ?? "").toLowerCase() ===
          definitionName) ||
      indexer["name"] === torrentIndexer.name,
    (item) => ({
      ...item,
      appProfileId: item["appProfileId"] || profileId,
      enable: true,
      name: torrentIndexer.name,
    }),
    (schema) =>
      implementationOf(schema) === "cardigann" &&
      String(schema["definitionName"] ?? "").toLowerCase() === definitionName,
    false,
  );
};

export const reconcileProwlarr = async (
  prowlarr: Client,
  targets: Targets,
  keys: Record<string, string>,
): Promise<number> => {
  await upsert(
    prowlarr,
    "indexerproxy",
    (proxy) => implementationOf(proxy) === "flaresolverr",
    (item, isCreating) =>
      setFields(
        { ...item, ...(isCreating && { name: "FlareSolverr" }) },
        { host: targets.flaresolverrUrl },
        isCreating,
      ),
    "FlareSolverr",
    false,
  );
  const appChanges = await reconcileProwlarrApps(prowlarr, targets, keys);
  const indexerChanges = await reconcileTorrentIndexer(
    prowlarr,
    targets.torrentIndexer,
  );
  return appChanges + indexerChanges;
};
