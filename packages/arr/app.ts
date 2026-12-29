// Downstream *arr application reconciliation: RootFolders, qBittorrent
// download client, Prowlarr Torznab URL normalization/re-enablement, and
// Lidarr's manual LimeTorrents Torznab entry.

import type { AppTargets, Targets } from "./targets.ts";

import { asRecords } from "../ts-lib/guards.ts";
import { stripTrailingSlashes } from "../ts-lib/strings.ts";
import {
  ENABLE_FLAGS,
  getField,
  hasRootFolder,
  isApiKeyField,
  normalizeProwlarrUrl,
  parseUrl,
  rootFolderPayload,
  setFields,
} from "./fields.ts";
import {
  reconcileMetadataProfiles,
  reconcileQualityProfiles,
} from "./profiles.ts";
import {
  type Client,
  implementationOf,
  reconcileSingleton,
  upsert,
  upsertRecord,
} from "./servarr.ts";

const ensureRootFolder = async (
  client: Client,
  name: string,
  config: AppTargets,
): Promise<number> => {
  const folderEndpoint =
    config.apiVersion === "v3" ? "rootfolder" : "rootFolder";

  const existing = asRecords(await client.req("GET", folderEndpoint));
  if (hasRootFolder(existing, config.rootFolder)) return 0;

  const qualityProfiles =
    config.apiVersion === "v1"
      ? asRecords(await client.req("GET", "qualityprofile"))
      : [];

  const metadataProfiles =
    config.apiVersion === "v1"
      ? asRecords(await client.req("GET", "metadataprofile"))
      : [];

  const payload = rootFolderPayload(
    existing,
    config.rootFolder,
    name,
    config.apiVersion,
    qualityProfiles,
    metadataProfiles,
  );

  if (payload === null) return 0;

  await client.req("POST", folderEndpoint, payload);
  return 1;
};

const warnIndexerDomainFields = (
  name: string,
  indexer: Record<string, unknown>,
  prowlarrDomain: string,
): void => {
  const fields = asRecords(indexer["fields"]);

  for (const field of fields) {
    if (isApiKeyField(field) || field["name"] === "baseUrl") continue;
    const value = String(field["value"] ?? "");

    if (value.includes(prowlarrDomain)) {
      console.log(
        `arr-reconcile: warning ${name} indexer field=${String(field["name"])} id=${String(indexer["id"])} name=${String(indexer["name"] ?? "")} val=${value}`,
      );
    }
  }
};

const warnUnnormalizedIndexer = (
  name: string,
  indexer: Record<string, unknown>,
  rawUrl: string,
  prowlarrDomain: string,
): void => {
  if (rawUrl.includes(prowlarrDomain)) {
    console.log(
      `arr-reconcile: warning ${name} indexer unnormalized: id=${String(indexer["id"])} name=${String(indexer["name"] ?? "")} impl=${String(indexer["implementation"] ?? "")} baseUrl=${rawUrl}`,
    );
    return;
  }

  if (rawUrl === "") {
    return;
  }

  const host = parseUrl(rawUrl).netloc.toLowerCase() || rawUrl;
  console.log(
    `arr-reconcile: warning ${name} indexer host=${host} id=${String(indexer["id"])} name=${String(indexer["name"] ?? "")} impl=${String(indexer["implementation"] ?? "")} baseUrl=${rawUrl} is not a known Prowlarr listener; repoint or delete the indexer`,
  );
};

const reconcileAppIndexers = async (
  client: Client,
  name: string,
  targets: Targets,
  knownHosts: ReadonlySet<string>,
  prowlarrKey: string,
): Promise<number> => {
  let mutations = 0;
  const indexers = asRecords(await client.req("GET", "indexer"));

  for (const indexer of indexers) {
    warnIndexerDomainFields(name, indexer, targets.prowlarrDomain);
    const rawUrl = String(getField(indexer, "baseUrl") ?? "");

    const normalized = normalizeProwlarrUrl(
      rawUrl,
      targets.prowlarrUrl,
      knownHosts,
    );

    if (normalized === null) {
      warnUnnormalizedIndexer(name, indexer, rawUrl, targets.prowlarrDomain);
      continue;
    }

    if (normalized !== rawUrl) {
      console.log(
        `arr-reconcile: normalizing ${name} indexer id=${String(indexer["id"])} name=${String(indexer["name"] ?? "")} impl=${String(indexer["implementation"] ?? "")} ${rawUrl} -> ${normalized}`,
      );
    }

    const flagged = { ...indexer };

    for (const flag of ENABLE_FLAGS) {
      if (Object.hasOwn(flagged, flag)) flagged[flag] = true;
    }

    const updated = setFields(
      flagged,
      { apiKey: prowlarrKey, baseUrl: normalized },
      false,
    );

    // Servarr masks apiKey on GET, so a rotated key is undetectable: always
    // write it, and count only visible drift.
    mutations += await upsertRecord(
      client,
      "indexer",
      indexer,
      undefined,
      () => updated,
      true,
    );
  }

  return mutations;
};

const reconcileLidarrLimeTorrents = async (
  client: Client,
  prowlarrUrl: string,
  prowlarrKey: string,
  ltId: number,
): Promise<number> => {
  return await upsert(
    client,
    "indexer",
    (indexer) =>
      implementationOf(indexer) === "torznab" &&
      stripTrailingSlashes(String(getField(indexer, "baseUrl") ?? "")).endsWith(
        `/${ltId}`,
      ),
    (item, isCreating) => {
      const withFlags: Record<string, unknown> = {
        ...item,
        name: "LimeTorrents (Prowlarr)",
      };

      for (const flag of ENABLE_FLAGS) withFlags[flag] = true;
      const categories = getField(item, "categories");
      return setFields(
        withFlags,
        {
          apiKey: prowlarrKey,
          apiPath: "/api",
          baseUrl: `${stripTrailingSlashes(prowlarrUrl)}/${ltId}/`,
          categories:
            !Array.isArray(categories) || categories.length === 0
              ? [3000, 3010, 3020, 3030, 3040]
              : categories,
        },
        isCreating,
      );
    },
    "Torznab",
    true,
  );
};

export const reconcileApp = async (
  client: Client,
  name: string,
  config: AppTargets,
  targets: Targets,
  knownHosts: ReadonlySet<string>,
  prowlarrKey: string,
  ltId: null | number,
): Promise<number> => {
  // Reconcile metadata/quality profiles before creating a root folder so a
  // cold v1 database immediately binds the declared All-in-One/Standard IDs.
  let mutations = await reconcileMetadataProfiles(
    client,
    name,
    config.metadataProfiles,
  );

  mutations += await reconcileQualityProfiles(
    client,
    name,
    config.qualityProfiles,
  );
  mutations += await ensureRootFolder(client, name, config);

  const qbUpdates: Record<string, unknown> = {
    host: targets.qbittorrent.host,
    port: targets.qbittorrent.port,
    urlBase: targets.qbittorrent.urlBase,
    useSsl: targets.qbittorrent.useSsl,
  };

  if (config.categoryField !== undefined && config.category !== undefined) {
    qbUpdates[config.categoryField] = config.category;
  }

  mutations += await upsert(
    client,
    "downloadclient",
    (candidate) => implementationOf(candidate) === "qbittorrent",
    (item, isCreating) =>
      setFields(
        {
          ...item,
          ...(isCreating && { name: "qBittorrent" }),
          enable: true,
        },
        qbUpdates,
        isCreating,
      ),
    "QBittorrent",
    false,
  );

  if (config.mediaManagement !== undefined) {
    mutations += await reconcileSingleton(
      client,
      "config/mediamanagement",
      config.mediaManagement,
    );
  }

  if (config.naming !== undefined) {
    mutations += await reconcileSingleton(
      client,
      "config/naming",
      config.naming,
    );
  }

  mutations += await reconcileAppIndexers(
    client,
    name,
    targets,
    knownHosts,
    prowlarrKey,
  );

  if (name === "lidarr" && ltId !== null) {
    mutations += await reconcileLidarrLimeTorrents(
      client,
      targets.prowlarrUrl,
      prowlarrKey,
      ltId,
    );
  }

  return mutations;
};
