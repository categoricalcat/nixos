// Declarative Lidarr/Readarr v1 metadata and quality profile reconciliation:
// converges existing profiles by name (never mutating built-in "None") or
// creates missing ones from server schemas, failing closed on unknown quality,
// album-type, or release-status names.

import { isDeepStrictEqual } from "node:util";

import { asRecords, isRecord } from "../ts-lib/guards.ts";
import { type Client } from "./servarr.ts";

export interface LidarrMetadataProfileTarget {
  name: string;
  primaryAlbumTypes: string[];
  releaseStatuses: string[];
  secondaryAlbumTypes: string[];
}

export type MetadataProfileTarget =
  LidarrMetadataProfileTarget | ReadarrMetadataProfileTarget;

export interface QualityProfileTarget {
  allowed: string[];
  cutoff: string;
  name: string;
  upgradeAllowed: boolean;
}

export interface ReadarrMetadataProfileTarget {
  allowedLanguages?: string;
  ignored?: string[];
  minPages?: number;
  minPopularity?: number;
  name: string;
  skipMissingDate?: boolean;
  skipMissingIsbn?: boolean;
  skipPartsAndSets?: boolean;
  skipSeriesSecondary?: boolean;
}

const lowerName = (entry: Record<string, unknown>): string =>
  String(entry["name"] ?? "").toLowerCase();

const findByName = (
  profiles: readonly Record<string, unknown>[],
  name: string,
): Record<string, unknown> | undefined =>
  profiles.find((entry) => lowerName(entry) === name.toLowerCase());

const saveProfile = async (
  client: Client,
  endpoint: string,
  current: Record<string, unknown> | undefined,
  next: Record<string, unknown>,
): Promise<number> => {
  if (current === undefined) {
    await client.req("POST", endpoint, next);
    return 1;
  }

  if (isDeepStrictEqual(next, current)) return 0;
  await client.req("PUT", `${endpoint}/${String(current["id"])}`, next);
  return 1;
};

const patchToggleEntries = (
  entries: unknown,
  nestedKey: string,
  allowedNames: readonly string[],
  fieldLabel: string,
  context: string,
): Record<string, unknown>[] => {
  const list = asRecords(entries);

  if (list.length === 0) {
    throw new Error(`${context}: missing ${fieldLabel} entries on server`);
  }

  const desired = new Set(allowedNames.map((entry) => entry.toLowerCase()));
  const matched = new Set<string>();

  const updated = list.map((entry) => {
    const nested = entry[nestedKey];

    if (!isRecord(nested) || typeof nested["name"] !== "string") {
      throw new TypeError(`${context}: malformed ${fieldLabel} entry`);
    }

    const lower = nested["name"].toLowerCase();
    const isAllowed = desired.has(lower);
    if (isAllowed) matched.add(lower);
    return { ...entry, allowed: isAllowed };
  });

  for (const name of allowedNames) {
    if (!matched.has(name.toLowerCase())) {
      throw new Error(`${context}: unknown ${fieldLabel} '${name}'`);
    }
  }

  return updated;
};

export const applyLidarrMetadataTarget = (
  base: Record<string, unknown>,
  target: LidarrMetadataProfileTarget,
  appName: string,
): Record<string, unknown> => {
  const context = `${appName} metadataProfile ${target.name}`;
  return {
    ...base,
    name: target.name,
    primaryAlbumTypes: patchToggleEntries(
      base["primaryAlbumTypes"],
      "albumType",
      target.primaryAlbumTypes,
      "primaryAlbumTypes",
      context,
    ),
    releaseStatuses: patchToggleEntries(
      base["releaseStatuses"],
      "releaseStatus",
      target.releaseStatuses,
      "releaseStatuses",
      context,
    ),
    secondaryAlbumTypes: patchToggleEntries(
      base["secondaryAlbumTypes"],
      "albumType",
      target.secondaryAlbumTypes,
      "secondaryAlbumTypes",
      context,
    ),
  };
};

const nextMetadataProfile = (
  existing: readonly Record<string, unknown>[],
  current: Record<string, unknown> | undefined,
  target: MetadataProfileTarget,
  appName: string,
): Record<string, unknown> => {
  if (!("primaryAlbumTypes" in target)) return { ...current, ...target };

  // A new Lidarr profile borrows another profile's album-type and status lists.
  const template =
    current ?? existing.find((entry) => lowerName(entry) !== "none");

  if (template === undefined) {
    throw new Error(
      `${appName}: no template metadataprofile available for ${target.name}`,
    );
  }

  const next = applyLidarrMetadataTarget(template, target, appName);
  if (current === undefined) delete next["id"];
  return next;
};

export const reconcileMetadataProfiles = async (
  client: Client,
  appName: string,
  targets: readonly MetadataProfileTarget[] | undefined,
): Promise<number> => {
  if (targets === undefined || targets.length === 0) return 0;
  const existing = asRecords(await client.req("GET", "metadataprofile"));
  let mutations = 0;

  for (const target of targets) {
    if (target.name.toLowerCase() === "none") {
      throw new Error(`${appName}: refusing to modify built-in None profile`);
    }

    const current = findByName(existing, target.name);
    mutations += await saveProfile(
      client,
      "metadataprofile",
      current,
      nextMetadataProfile(existing, current, target, appName),
    );
  }

  return mutations;
};

const qualityMeta = (
  entry: Record<string, unknown>,
  context: string,
): { id: number; name: string } => {
  const quality = entry["quality"];

  if (
    !isRecord(quality) ||
    typeof quality["id"] !== "number" ||
    typeof quality["name"] !== "string"
  ) {
    throw new TypeError(`${context}: malformed quality item`);
  }

  return { id: quality["id"], name: quality["name"].toLowerCase() };
};

interface QualityItem {
  children: Record<string, unknown>[];
  entry: Record<string, unknown>;
  id: number;
  names: string[];
}

// A group is addressed by its own name or any member's, and Servarr allows or
// cuts off a group only as a whole, so its id stands in for every member.
const parseQualityItem = (
  entry: Record<string, unknown>,
  context: string,
): QualityItem => {
  const children = asRecords(entry["items"]);

  if (children.length === 0) {
    const { id, name } = qualityMeta(entry, context);
    return { children, entry, id, names: [name] };
  }

  const id = entry["id"];

  if (typeof id !== "number") {
    throw new TypeError(
      `${context}: quality group '${String(entry["name"])}' missing numeric id`,
    );
  }

  return {
    children,
    entry,
    id,
    names: [
      lowerName(entry),
      ...children.map((child) => qualityMeta(child, context).name),
    ],
  };
};

export const applyQualityProfileTarget = (
  base: Record<string, unknown>,
  target: QualityProfileTarget,
  appName: string,
): Record<string, unknown> => {
  const context = `${appName} qualityProfile ${target.name}`;

  const items = asRecords(base["items"]).map((entry) =>
    parseQualityItem(entry, context),
  );

  if (items.length === 0) {
    throw new Error(`${context}: missing quality items on server`);
  }

  const known = new Set(items.flatMap(({ names }) => names));

  for (const name of target.allowed) {
    if (!known.has(name.toLowerCase())) {
      throw new Error(`${context}: unknown quality '${name}'`);
    }
  }

  const allowed = new Set(target.allowed.map((name) => name.toLowerCase()));

  const isAllowed = ({ names }: QualityItem): boolean =>
    names.some((name) => allowed.has(name));

  const cutoff = items.find(({ names }) =>
    names.includes(target.cutoff.toLowerCase()),
  );

  if (cutoff === undefined) {
    throw new Error(`${context}: unknown cutoff '${target.cutoff}'`);
  }

  if (!isAllowed(cutoff)) {
    throw new Error(
      `${context}: cutoff '${target.cutoff}' must be included in allowed qualities`,
    );
  }

  return {
    ...base,
    cutoff: cutoff.id,
    items: items.map((item) => ({
      ...item.entry,
      allowed: isAllowed(item),
      ...(item.children.length > 0 && {
        items: item.children.map((child) => ({
          ...child,
          allowed: isAllowed(item),
        })),
      }),
    })),
    name: target.name,
    upgradeAllowed: target.upgradeAllowed,
  };
};

export const reconcileQualityProfiles = async (
  client: Client,
  appName: string,
  targets: readonly QualityProfileTarget[] | undefined,
): Promise<number> => {
  if (targets === undefined || targets.length === 0) return 0;
  const existing = asRecords(await client.req("GET", "qualityprofile"));
  let mutations = 0;

  for (const target of targets) {
    const current = findByName(existing, target.name);
    const base = current ?? (await client.req("GET", "qualityprofile/schema"));

    if (!isRecord(base)) {
      throw new TypeError(
        `${appName}: qualityprofile/schema returned non-object payload`,
      );
    }

    const next = applyQualityProfileTarget(base, target, appName);
    if (current === undefined) delete next["id"];
    mutations += await saveProfile(client, "qualityprofile", current, next);
  }

  return mutations;
};
