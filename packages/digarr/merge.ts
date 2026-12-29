// Pure validation, Jellyfin identity resolution, and idempotent diff helpers
// for digarr-reconcile. Zero I/O; covered by unit and seeded property tests.

import { isDeepStrictEqual } from "node:util";

export interface AiTarget {
  baseUrl: string;
  model: string;
  provider: string;
}

export interface DesiredTarget {
  config: Record<string, unknown>;
  name: string;
  secretKeys: readonly string[];
  type: "jellyfin-playlist" | "lidarr" | "slskd";
}

export interface DigarrTargets {
  ai?: AiTarget;
  allowedOrigin: string;
  baseUrl: string;
  jellyfin?: JellyfinTarget;
  lidarr?: LidarrTarget;
  proxyUser: string;
  slskd?: SlskdTarget;
}

export interface JellyfinTarget {
  apiKeyCredential: string;
  libraryName: string;
  url: string;
  username: string;
}

export interface LidarrTarget {
  apiKeyCredential: string;
  publicUrl?: string;
  url: string;
}

export interface SettingsDiff {
  drifted: boolean;
  patch: Record<string, unknown>;
}

export interface SlskdTarget {
  apiKeyCredential: string;
  lidarrDownloadPath?: string;
  url: string;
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

export const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

export const stripTrailingSlashes = (value: string): string => {
  let end = value.length;

  while (end > 0 && value.charAt(end - 1) === "/") end -= 1;

  return value.slice(0, end);
};

const requireString = (
  record: Record<string, unknown>,
  key: string,
  context: string,
): string => {
  const value = record[key];

  if (typeof value !== "string" || value.trim() === "") {
    throw new Error(`invalid ${context}.${key}: expected non-empty string`);
  }

  return value;
};

const optionalString = (
  record: Record<string, unknown>,
  key: string,
  context: string,
): string | undefined =>
  record[key] === undefined ? undefined : requireString(record, key, context);

const parseLidarr = (value: unknown): LidarrTarget => {
  if (!isRecord(value)) throw new Error("invalid lidarr: expected object");
  const publicUrl = optionalString(value, "publicUrl", "lidarr");
  return {
    apiKeyCredential: requireString(value, "apiKeyCredential", "lidarr"),
    ...(publicUrl !== undefined && { publicUrl }),
    url: stripTrailingSlashes(requireString(value, "url", "lidarr")),
  };
};

const parseAi = (value: unknown): AiTarget => {
  if (!isRecord(value)) throw new Error("invalid ai: expected object");
  return {
    baseUrl: stripTrailingSlashes(requireString(value, "baseUrl", "ai")),
    model: requireString(value, "model", "ai"),
    provider: requireString(value, "provider", "ai"),
  };
};

const parseJellyfin = (value: unknown): JellyfinTarget => {
  if (!isRecord(value)) throw new Error("invalid jellyfin: expected object");
  return {
    apiKeyCredential: requireString(value, "apiKeyCredential", "jellyfin"),
    libraryName: requireString(value, "libraryName", "jellyfin"),
    url: stripTrailingSlashes(requireString(value, "url", "jellyfin")),
    username: requireString(value, "username", "jellyfin"),
  };
};

const parseSlskd = (value: unknown): SlskdTarget => {
  if (!isRecord(value)) throw new Error("invalid slskd: expected object");

  const lidarrDownloadPath = optionalString(
    value,
    "lidarrDownloadPath",
    "slskd",
  );

  return {
    apiKeyCredential: requireString(value, "apiKeyCredential", "slskd"),
    ...(lidarrDownloadPath !== undefined && { lidarrDownloadPath }),
    url: stripTrailingSlashes(requireString(value, "url", "slskd")),
  };
};

export const parseTargets = (value: unknown): DigarrTargets => {
  if (!isRecord(value)) {
    throw new Error("invalid digarr reconcile targets: expected object");
  }

  return {
    ...(value["ai"] !== undefined && { ai: parseAi(value["ai"]) }),
    allowedOrigin: stripTrailingSlashes(
      requireString(value, "allowedOrigin", "targets"),
    ),
    baseUrl: stripTrailingSlashes(requireString(value, "baseUrl", "targets")),
    ...(value["jellyfin"] !== undefined && {
      jellyfin: parseJellyfin(value["jellyfin"]),
    }),
    ...(value["lidarr"] !== undefined && {
      lidarr: parseLidarr(value["lidarr"]),
    }),
    proxyUser: requireString(value, "proxyUser", "targets"),
    ...(value["slskd"] !== undefined && { slskd: parseSlskd(value["slskd"]) }),
  };
};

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
