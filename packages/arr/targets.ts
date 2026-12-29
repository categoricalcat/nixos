// Strict schema parsing and validation for Nix-generated arr-reconcile targets:
// validates apps, qBittorrent settings, Lidarr/Readarr profile targets, and
// Prowlarr indexer declarations while failing closed on duplicates, unknown
// Readarr profile keys, generic removed implementations, or overlap between
// declared and removed indexers.

import type {
  MetadataProfileTarget,
  QualityProfileTarget,
} from "./profiles.ts";

import { isRecord } from "./guards.ts";
import { indexerIdentityKey } from "./prowlarr.ts";

export interface AppTargets {
  apiVersion: string;
  category?: string;
  categoryField?: string;
  mediaManagement?: Record<string, unknown>;
  metadataProfiles?: MetadataProfileTarget[];
  naming?: Record<string, unknown>;
  qualityProfiles?: QualityProfileTarget[];
  rootFolder: string;
  url: string;
}

export interface ProwlarrIndexerTarget {
  definitionName?: string;
  fields?: Record<string, unknown>;
  flaresolverr: boolean;
  implementation: string;
  name: string;
  required: boolean;
  schemaName?: string;
}

export interface Targets {
  apps: Record<string, AppTargets>;
  flaresolverrUrl: string;
  prowlarrDomain: string;
  prowlarrIndexers: ProwlarrIndexerTarget[];
  prowlarrUrl: string;
  qbittorrent: {
    host: string;
    port: number;
    urlBase: string;
    useSsl: boolean;
  };
  removedProwlarrIndexers?: string[];
}

const GENERIC_IMPLEMENTATIONS = new Set(["cardigann", "torznab"]);

const READARR_METADATA_KEYS = new Set([
  "allowedLanguages",
  "ignored",
  "minPages",
  "minPopularity",
  "name",
  "skipMissingDate",
  "skipMissingIsbn",
  "skipPartsAndSets",
  "skipSeriesSecondary",
]);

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

const requiresBoolean = (
  record: Record<string, unknown>,
  key: string,
  context: string,
): boolean => {
  const value = record[key];

  if (typeof value !== "boolean") {
    throw new TypeError(`invalid ${context}.${key}: expected boolean`);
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

const requireStringArray = (
  record: Record<string, unknown>,
  key: string,
  context: string,
  isEmptyAllowed = false,
): string[] => {
  const value = record[key];

  if (!Array.isArray(value) || (!isEmptyAllowed && value.length === 0)) {
    throw new Error(
      `invalid ${context}.${key}: expected ${isEmptyAllowed ? "" : "non-empty "}string array`,
    );
  }

  return value.map((entry, index) => {
    if (typeof entry !== "string" || entry.trim() === "") {
      throw new Error(
        `invalid ${context}.${key}[${index}]: expected non-empty string`,
      );
    }

    return entry;
  });
};

const optionalNumber = (
  record: Record<string, unknown>,
  key: string,
  context: string,
): number | undefined => {
  const value = record[key];
  if (value === undefined) return undefined;

  if (typeof value !== "number" || !Number.isFinite(value) || value < 0) {
    throw new Error(`invalid ${context}.${key}: expected non-negative number`);
  }

  return value;
};

const optionalRecord = (
  record: Record<string, unknown>,
  key: string,
  context: string,
): Record<string, unknown> | undefined => {
  const value = record[key];
  if (value === undefined) return undefined;

  if (!isRecord(value)) {
    throw new Error(`invalid ${context}.${key}: expected object`);
  }

  return value;
};

const parseReadarrMetadataProfile = (
  record: Record<string, unknown>,
  name: string,
  context: string,
): MetadataProfileTarget => {
  for (const key of Object.keys(record)) {
    if (!READARR_METADATA_KEYS.has(key)) {
      throw new Error(`invalid ${context}: unknown Readarr field '${key}'`);
    }
  }

  const allowedLanguages =
    record["allowedLanguages"] === undefined
      ? undefined
      : requireString(record, "allowedLanguages", context, true);

  const ignored =
    record["ignored"] === undefined
      ? undefined
      : requireStringArray(record, "ignored", context, true);

  const minPages = optionalNumber(record, "minPages", context);
  const minPopularity = optionalNumber(record, "minPopularity", context);

  const readBool = (key: string): boolean | undefined =>
    record[key] === undefined
      ? undefined
      : requiresBoolean(record, key, context);

  const skipMissingDate = readBool("skipMissingDate");
  const skipMissingIsbn = readBool("skipMissingIsbn");
  const skipPartsAndSets = readBool("skipPartsAndSets");
  const skipSeriesSecondary = readBool("skipSeriesSecondary");

  return {
    ...(allowedLanguages !== undefined && { allowedLanguages }),
    ...(ignored !== undefined && { ignored }),
    ...(minPages !== undefined && { minPages }),
    ...(minPopularity !== undefined && { minPopularity }),
    name,
    ...(skipMissingDate !== undefined && { skipMissingDate }),
    ...(skipMissingIsbn !== undefined && { skipMissingIsbn }),
    ...(skipPartsAndSets !== undefined && { skipPartsAndSets }),
    ...(skipSeriesSecondary !== undefined && { skipSeriesSecondary }),
  };
};

const parseMetadataProfiles = (
  value: unknown,
  context: string,
): MetadataProfileTarget[] | undefined => {
  if (value === undefined) return undefined;

  if (!Array.isArray(value)) {
    throw new TypeError(`invalid ${context}.metadataProfiles: expected array`);
  }

  const seen = new Set<string>();

  return value.map((entry, index) => {
    const itemContext = `${context}.metadataProfiles[${index}]`;

    if (!isRecord(entry)) {
      throw new Error(`invalid ${itemContext}: expected object`);
    }

    const name = requireString(entry, "name", itemContext);
    const lower = name.toLowerCase();

    if (lower === "none") {
      throw new Error(
        `invalid ${itemContext}.name: refusing built-in None profile`,
      );
    }

    if (seen.has(lower)) {
      throw new Error(
        `invalid ${context}.metadataProfiles: duplicate profile name ${name}`,
      );
    }

    seen.add(lower);

    if (
      entry["primaryAlbumTypes"] !== undefined ||
      entry["secondaryAlbumTypes"] !== undefined ||
      entry["releaseStatuses"] !== undefined
    ) {
      return {
        name,
        primaryAlbumTypes: requireStringArray(
          entry,
          "primaryAlbumTypes",
          itemContext,
        ),
        releaseStatuses: requireStringArray(
          entry,
          "releaseStatuses",
          itemContext,
        ),
        secondaryAlbumTypes: requireStringArray(
          entry,
          "secondaryAlbumTypes",
          itemContext,
        ),
      };
    }

    return parseReadarrMetadataProfile(entry, name, itemContext);
  });
};

const parseQualityProfiles = (
  value: unknown,
  context: string,
): QualityProfileTarget[] | undefined => {
  if (value === undefined) return undefined;

  if (!Array.isArray(value)) {
    throw new TypeError(`invalid ${context}.qualityProfiles: expected array`);
  }

  const seen = new Set<string>();

  return value.map((entry, index) => {
    const itemContext = `${context}.qualityProfiles[${index}]`;

    if (!isRecord(entry)) {
      throw new Error(`invalid ${itemContext}: expected object`);
    }

    const name = requireString(entry, "name", itemContext);
    const lower = name.toLowerCase();

    if (seen.has(lower)) {
      throw new Error(
        `invalid ${context}.qualityProfiles: duplicate profile name ${name}`,
      );
    }

    seen.add(lower);
    return {
      allowed: requireStringArray(entry, "allowed", itemContext),
      cutoff: requireString(entry, "cutoff", itemContext),
      name,
      upgradeAllowed: requiresBoolean(entry, "upgradeAllowed", itemContext),
    };
  });
};

const parseCategoryPair = (
  record: Record<string, unknown>,
  context: string,
): { category?: string; categoryField?: string } => {
  const category = record["category"];
  const categoryField = record["categoryField"];

  if ((category === undefined) !== (categoryField === undefined)) {
    throw new Error(
      `invalid ${context}: category and categoryField must both be set or both omitted`,
    );
  }

  if (category === undefined) return {};

  if (
    typeof category !== "string" ||
    category === "" ||
    typeof categoryField !== "string" ||
    categoryField === ""
  ) {
    throw new Error(
      `invalid ${context}: category and categoryField must be non-empty strings`,
    );
  }

  return { category, categoryField };
};

const parseAppTarget = (name: string, value: unknown): AppTargets => {
  const context = `apps.${name}`;

  if (!isRecord(value)) {
    throw new Error(`invalid ${context}: expected object`);
  }

  const mediaManagement = optionalRecord(value, "mediaManagement", context);

  const metadataProfiles = parseMetadataProfiles(
    value["metadataProfiles"],
    context,
  );

  const naming = optionalRecord(value, "naming", context);

  const qualityProfiles = parseQualityProfiles(
    value["qualityProfiles"],
    context,
  );

  return {
    apiVersion: requireString(value, "apiVersion", context),
    ...parseCategoryPair(value, context),
    ...(mediaManagement !== undefined && { mediaManagement }),
    ...(metadataProfiles !== undefined && { metadataProfiles }),
    ...(naming !== undefined && { naming }),
    ...(qualityProfiles !== undefined && { qualityProfiles }),
    rootFolder: requireString(value, "rootFolder", context),
    url: requireString(value, "url", context),
  };
};

const parseProwlarrIndexerTarget = (
  value: unknown,
  index: number,
): ProwlarrIndexerTarget => {
  const context = `prowlarrIndexers[${index}]`;

  if (!isRecord(value)) {
    throw new Error(`invalid ${context}: expected object`);
  }

  const name = requireString(value, "name", context);
  const implementation = requireString(value, "implementation", context);
  const isFlaresolverr = requiresBoolean(value, "flaresolverr", context);
  const isRequired = requiresBoolean(value, "required", context);

  const isNeedsDefinition =
    implementation.toLowerCase() === "cardigann" ||
    value["definitionName"] !== undefined;

  const definitionName = isNeedsDefinition
    ? requireString(value, "definitionName", context)
    : undefined;

  const schemaName =
    value["schemaName"] === undefined
      ? undefined
      : requireString(value, "schemaName", context);

  const fields = optionalRecord(value, "fields", context);

  return {
    ...(definitionName !== undefined && { definitionName }),
    ...(fields !== undefined && { fields }),
    flaresolverr: isFlaresolverr,
    implementation,
    name,
    required: isRequired,
    ...(schemaName !== undefined && { schemaName }),
  };
};

const parseProwlarrIndexers = (
  record: Record<string, unknown>,
): {
  prowlarrIndexers: ProwlarrIndexerTarget[];
  removedProwlarrIndexers?: string[];
} => {
  const rawIndexers = record["prowlarrIndexers"];

  if (!Array.isArray(rawIndexers) || rawIndexers.length === 0) {
    throw new Error("invalid reconcile targets: missing prowlarrIndexers");
  }

  const removedProwlarrIndexers =
    record["removedProwlarrIndexers"] === undefined
      ? undefined
      : requireStringArray(record, "removedProwlarrIndexers", "targets", true);

  const removedList = removedProwlarrIndexers ?? [];
  const removedSet = new Set<string>();

  for (const id of removedList) {
    const lower = id.toLowerCase();

    if (GENERIC_IMPLEMENTATIONS.has(lower)) {
      throw new Error(
        `invalid targets.removedProwlarrIndexers: refusing generic implementation '${id}'`,
      );
    }

    removedSet.add(lower);
  }

  const seenNames = new Set<string>();
  const seenKeys = new Set<string>();

  const prowlarrIndexers = rawIndexers.map((entry, index) => {
    const target = parseProwlarrIndexerTarget(entry, index);
    const normalizedName = target.name.toLowerCase();
    const identityKey = indexerIdentityKey(target);
    const impl = target.implementation.toLowerCase();
    const definition = target.definitionName?.toLowerCase();

    if (seenNames.has(normalizedName)) {
      throw new Error(
        `invalid reconcile targets: duplicate prowlarrIndexer name ${target.name}`,
      );
    }

    if (seenKeys.has(identityKey)) {
      throw new Error(
        `invalid reconcile targets: duplicate prowlarrIndexer identity ${identityKey}`,
      );
    }

    const conflict = [definition, impl].find(
      (candidate): candidate is string =>
        candidate !== undefined && removedSet.has(candidate),
    );

    if (conflict !== undefined) {
      throw new Error(
        `invalid reconcile targets: prowlarrIndexer ${target.name} (${conflict}) also listed in removedProwlarrIndexers`,
      );
    }

    seenNames.add(normalizedName);
    seenKeys.add(identityKey);
    return target;
  });

  return {
    prowlarrIndexers,
    ...(removedProwlarrIndexers !== undefined && { removedProwlarrIndexers }),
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

  const { prowlarrIndexers, removedProwlarrIndexers } =
    parseProwlarrIndexers(value);

  return {
    apps,
    flaresolverrUrl: requireString(value, "flaresolverrUrl", "targets"),
    prowlarrDomain: requireString(value, "prowlarrDomain", "targets"),
    prowlarrIndexers,
    prowlarrUrl: requireString(value, "prowlarrUrl", "targets"),
    qbittorrent: {
      host: requireString(rawQbt, "host", "qbittorrent"),
      port: requirePort(rawQbt, "port", "qbittorrent"),
      urlBase: requireString(rawQbt, "urlBase", "qbittorrent", true),
      useSsl: rawQbt["useSsl"],
    },
    ...(removedProwlarrIndexers !== undefined && { removedProwlarrIndexers }),
  };
};
