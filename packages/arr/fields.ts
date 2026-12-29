// Pure Servarr JSON helpers shared by arr-reconcile: get/set on the
// { name, value } fields arrays the Servarr APIs use, apiKey masking for
// drift checks, Prowlarr URL normalization, and root folder payloads.

import { isDeepStrictEqual } from "node:util";

import { isRecord } from "./guards.ts";

export interface PatchResult {
  changed: boolean;
  next: Record<string, unknown>;
}

export const patchRecord = (
  current: Record<string, unknown>,
  desired: Record<string, unknown>,
): PatchResult => {
  const next = structuredClone(current);
  let isChanged = false;

  for (const [key, value] of Object.entries(desired)) {
    if (isDeepStrictEqual(next[key], value)) {
      continue;
    }

    next[key] = structuredClone(value);
    isChanged = true;
  }

  return { changed: isChanged, next };
};

export const ENABLE_FLAGS = [
  "enable",
  "enableRss",
  "enableAutomaticSearch",
  "enableInteractiveSearch",
] as const;

export const capitalize = (name: string): string =>
  `${name.charAt(0).toUpperCase()}${name.slice(1).toLowerCase()}`;

export const stripTrailingSlashes = (value: string): string => {
  let end = value.length;

  while (end > 0 && value.charAt(end - 1) === "/") end -= 1;

  return value.slice(0, end);
};

export const isApiKeyField = (field: Record<string, unknown>): boolean =>
  field["privacy"] === "apiKey" || field["name"] === "apiKey";

export const getField = (
  item: Record<string, unknown>,
  name: string,
): unknown => {
  const fields = item["fields"];
  if (!Array.isArray(fields)) return undefined;

  for (const field of fields) {
    if (isRecord(field) && field["name"] === name) {
      return field["value"];
    }
  }

  return undefined;
};

export const setFields = (
  item: Record<string, unknown>,
  updates: Record<string, unknown>,
  shouldInsert: boolean,
): Record<string, unknown> => {
  const out = structuredClone(item);
  const fields = out["fields"];
  const byName = new Map<string, Record<string, unknown>>();

  if (Array.isArray(fields)) {
    for (const field of fields) {
      if (isRecord(field) && typeof field["name"] === "string") {
        byName.set(field["name"], field);
      }
    }
  }

  for (const [name, value] of Object.entries(updates)) {
    const target = byName.get(name);

    if (target !== undefined) {
      target["value"] = value;
    } else if (shouldInsert) {
      if (!Array.isArray(out["fields"])) out["fields"] = [];
      (out["fields"] as unknown[]).push({ name, value });
    }
  }

  return out;
};

export const stripMasked = (
  item: Record<string, unknown>,
): Record<string, unknown> => {
  const out = structuredClone(item);
  const fields = out["fields"];

  if (Array.isArray(fields)) {
    for (const field of fields) {
      if (isRecord(field) && isApiKeyField(field)) {
        delete field["value"];
      }
    }
  }

  return out;
};

// Minimal authority parse mirroring python's urlparse netloc/port semantics;
// WHATWG URLs would normalize away scheme-default ports and break the
// :80/:443 alias matching.
export interface UrlParts {
  netloc: string;
  path: string;
  scheme: string;
}

export const parseUrl = (raw: string): UrlParts => {
  const match = /^([a-z][a-z0-9+.-]*):\/\/([^/?#]*)([^?#]*)/i.exec(raw);
  if (match === null) return { netloc: "", path: "", scheme: "" };
  return {
    netloc: match[2] ?? "",
    path: match[3] ?? "",
    scheme: (match[1] ?? "").toLowerCase(),
  };
};

export const prowlarrHosts = (
  prowlarrUrl: string,
  prowlarrDomain: string,
): ReadonlySet<string> => {
  const parsed = parseUrl(prowlarrUrl);
  const domain = prowlarrDomain.toLowerCase();

  const hosts = new Set<string>([
    `${domain}:80`,
    `${domain}:443`,
    domain,
    parsed.netloc.toLowerCase(),
  ]);

  const portMatch = /:(\d+)$/.exec(parsed.netloc);

  if (portMatch !== null) {
    const port = Number(portMatch[1]);
    hosts.add(`127.0.0.1:${port}`);
    hosts.add(`localhost:${port}`);
  }

  return hosts;
};

export const normalizeProwlarrUrl = (
  rawUrl: string,
  prowlarrUrl: string,
  knownHosts: ReadonlySet<string>,
): null | string => {
  const cleaned = rawUrl.trim();
  const parsed = parseUrl(cleaned);

  if (parsed.netloc === "" || !knownHosts.has(parsed.netloc.toLowerCase())) {
    return null;
  }

  const targetBase = stripTrailingSlashes(prowlarrUrl);
  const target = parseUrl(targetBase);
  const prefix = stripTrailingSlashes(target.path);

  if (
    cleaned.startsWith(targetBase) &&
    parsed.netloc === target.netloc &&
    (prefix === "" || parsed.path.startsWith(`${prefix}/`))
  ) {
    return cleaned;
  }

  const relativePath =
    prefix !== "" &&
    (parsed.path === prefix || parsed.path.startsWith(`${prefix}/`))
      ? parsed.path.slice(prefix.length)
      : parsed.path;

  return `${targetBase}${relativePath === "" ? "/" : relativePath}`;
};

export const hasRootFolder = (
  existing: readonly unknown[],
  targetPath: string,
): boolean => {
  const normalizedTarget = stripTrailingSlashes(targetPath);
  return existing.some(
    (folder) =>
      isRecord(folder) &&
      stripTrailingSlashes(String(folder["path"] ?? "")) === normalizedTarget,
  );
};

export const rootFolderPayload = (
  existing: readonly unknown[],
  targetPath: string,
  appName: string,
  apiVersion: string,
  qualityProfiles: readonly unknown[],
  metadataProfiles: readonly unknown[],
): null | Record<string, unknown> => {
  if (hasRootFolder(existing, targetPath)) return null;
  if (apiVersion === "v3") return { path: targetPath };

  const qp =
    qualityProfiles.find(
      (profile) => isRecord(profile) && profile["name"] === "All-in-One",
    ) ??
    qualityProfiles.find(
      (profile) => isRecord(profile) && profile["name"] === "Standard",
    ) ??
    qualityProfiles[0];

  const mp =
    metadataProfiles.find(
      (profile) => isRecord(profile) && profile["name"] === "Standard",
    ) ?? metadataProfiles[0];

  if (!isRecord(qp) || !isRecord(mp)) {
    throw new Error(`missing quality or metadata profile for ${appName}`);
  }

  return {
    defaultMetadataProfileId: mp["id"],
    defaultMonitorOption: "all",
    defaultNewItemMonitorOption: "all",
    defaultQualityProfileId: qp["id"],
    defaultTags: [],
    name: capitalize(appName),
    path: targetPath,
  };
};
