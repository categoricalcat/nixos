// Pure validation, Jellyfin identity resolution, and idempotent diff helpers
// for digarr-reconcile. Zero I/O; covered by unit and seeded property tests.

import { isDeepStrictEqual } from "node:util";

import { isRecord } from "../ts-lib/guards.ts";
import {
  decodeOrThrow,
  NonBlankString,
  Schema,
  WithoutTrailingSlashes,
} from "../ts-lib/schema.ts";

export interface DesiredTarget {
  config: Record<string, unknown>;
  name: string;
  secretKeys: readonly string[];
  type: "jellyfin-playlist" | "lidarr" | "slskd";
}

export interface SettingsDiff {
  drifted: boolean;
  patch: Record<string, unknown>;
}

export interface TargetDiff {
  action: "create" | "noop" | "update";
  drifted: boolean;
  existingId?: number;
  payload?: Record<string, unknown>;
}

export interface TargetRow {
  config: Record<string, unknown>;
  enabled: boolean;
  id: number;
  name: string;
  owned?: boolean;
  type: string;
  userId?: number;
}

export const MASKED_SECRET = "***";

const endpoint = NonBlankString.pipe(WithoutTrailingSlashes);
const connection = { apiKeyCredential: NonBlankString, url: endpoint };

const optionalText = Schema.optionalKey(NonBlankString);

const Targets = Schema.Struct({
  ai: Schema.optionalKey(
    Schema.Struct({
      baseUrl: endpoint,
      model: NonBlankString,
      provider: NonBlankString,
    }),
  ),
  allowedOrigin: endpoint,
  baseUrl: endpoint,
  jellyfin: Schema.optionalKey(
    Schema.Struct({
      ...connection,
      libraryName: NonBlankString,
      username: NonBlankString,
    }),
  ),
  lidarr: Schema.optionalKey(
    Schema.Struct({
      ...connection,
      publicUrl: optionalText,
    }),
  ),
  proxyUser: NonBlankString,
  slskd: Schema.optionalKey(
    Schema.Struct({
      ...connection,
      lidarrDownloadPath: optionalText,
    }),
  ),
});

export type DigarrTargets = typeof Targets.Type;

export const parseTargets = (value: unknown): DigarrTargets =>
  decodeOrThrow(Targets, value, "invalid digarr reconcile targets");

export const findJellyfinUserId = (
  users: readonly unknown[],
  username: string,
): string | undefined => {
  const wanted = username.toLowerCase();

  for (const entry of users) {
    if (
      isRecord(entry) &&
      typeof entry["Name"] === "string" &&
      typeof entry["Id"] === "string" &&
      entry["Name"].toLowerCase() === wanted
    ) {
      return entry["Id"];
    }
  }

  return undefined;
};

const extractViewItems = (viewsResponse: unknown): readonly unknown[] => {
  if (isRecord(viewsResponse) && Array.isArray(viewsResponse["Items"])) {
    return viewsResponse["Items"];
  }

  return Array.isArray(viewsResponse) ? viewsResponse : [];
};

export const findJellyfinMusicLibraryId = (
  viewsResponse: unknown,
  libraryName: string,
): string | undefined => {
  const items = extractViewItems(viewsResponse);
  const wanted = libraryName.toLowerCase();
  const musicIds: string[] = [];

  for (const entry of items) {
    if (!isRecord(entry) || typeof entry["Id"] !== "string") continue;

    const collectionType =
      typeof entry["CollectionType"] === "string"
        ? entry["CollectionType"].toLowerCase()
        : undefined;

    const isMusicType = collectionType === "music";

    if (
      typeof entry["Name"] === "string" &&
      entry["Name"].toLowerCase() === wanted &&
      (collectionType === undefined || isMusicType)
    ) {
      return entry["Id"];
    }

    if (isMusicType) musicIds.push(entry["Id"]);
  }

  // A sole renamed music library is unambiguous; several are not.
  return musicIds.length === 1 ? musicIds[0] : undefined;
};

export const diffSettings = (
  current: Record<string, unknown>,
  desired: Record<string, unknown>,
  secrets: Record<string, string>,
  desiredPreferences: Record<string, unknown> = {},
): SettingsDiff => {
  const patch: Record<string, unknown> = {};
  let isDrifted = false;

  for (const [key, value] of Object.entries(desired)) {
    if (isDeepStrictEqual(current[key], value)) {
      continue;
    }

    patch[key] = value;
    isDrifted = true;
  }

  const currentPreferences = isRecord(current["preferences"])
    ? current["preferences"]
    : {};

  const preferencesPatch: Record<string, unknown> = {};

  for (const [key, value] of Object.entries(desiredPreferences)) {
    if (isDeepStrictEqual(currentPreferences[key], value)) {
      continue;
    }

    preferencesPatch[key] = value;
    isDrifted = true;
  }

  if (Object.keys(preferencesPatch).length > 0) {
    patch["preferences"] = preferencesPatch;
  }

  for (const [key, secret] of Object.entries(secrets)) {
    patch[key] = secret;

    if (current[key] !== MASKED_SECRET) {
      isDrifted = true;
    }
  }

  return { drifted: isDrifted, patch };
};

export const findMatchingTarget = (
  existing: readonly TargetRow[],
  type: DesiredTarget["type"],
  name: string,
  callerUserId?: number,
): TargetRow | undefined => {
  const wanted = name.toLowerCase();
  return existing.find(
    (row) =>
      row.type === type &&
      row.name.toLowerCase() === wanted &&
      row.owned !== false &&
      (row.owned === true ||
        (callerUserId !== undefined && row.userId === callerUserId)),
  );
};

export const diffTarget = (
  existing: readonly TargetRow[],
  desired: DesiredTarget,
  callerUserId?: number,
): TargetDiff => {
  const match = findMatchingTarget(
    existing,
    desired.type,
    desired.name,
    callerUserId,
  );

  if (match === undefined) {
    return {
      action: "create",
      drifted: true,
      payload: {
        config: structuredClone(desired.config),
        name: desired.name,
        type: desired.type,
      },
    };
  }

  const secretSet = new Set(desired.secretKeys);
  const configPatch: Record<string, unknown> = {};
  let isDrifted = match.name !== desired.name || !match.enabled;

  for (const [key, value] of Object.entries(desired.config)) {
    if (secretSet.has(key)) {
      configPatch[key] = value;

      if (match.config[key] !== MASKED_SECRET) {
        isDrifted = true;
      }

      continue;
    }

    if (isDeepStrictEqual(match.config[key], value)) {
      continue;
    }

    configPatch[key] = value;
    isDrifted = true;
  }

  if (!isDrifted && Object.keys(configPatch).length === 0) {
    return { action: "noop", drifted: false, existingId: match.id };
  }

  return {
    action: "update",
    drifted: isDrifted,
    existingId: match.id,
    payload: {
      ...(Object.keys(configPatch).length > 0 && { config: configPatch }),
      ...(!match.enabled && { enabled: true }),
      ...(match.name !== desired.name && { name: desired.name }),
    },
  };
};
