// Pure JSON partial-merge, media-path diff, and GUID-set helpers.

import { isDeepStrictEqual } from "node:util";

import { isRecord, stripTrailingSlashes } from "./guards.ts";

const FORBIDDEN_KEYS = new Set(["__proto__", "constructor", "prototype"]);

// Deep partial merge: plain objects merge recursively so unmanaged Jellyfin
// keys stay untouched; arrays and primitives replace wholesale.
// Laws (checked by property tests in merge.test.ts):
//   - Right identity: mergePatch(c, {}) == c
//   - Right absorption (idempotence): mergePatch(mergePatch(c, d), d) == mergePatch(c, d)
//   - Frame: keys absent from d are preserved from c at every nesting depth
//   - Purity: neither c nor d is mutated
//   - Associativity holds on schema-compatible patches (not when a key flips
//     between plain object and non-object)
export const mergePatch = (
  current: Record<string, unknown>,
  desired: Record<string, unknown>,
): Record<string, unknown> => {
  const result: Record<string, unknown> = structuredClone(current);

  for (const [key, desiredValue] of Object.entries(desired)) {
    if (desiredValue === undefined || FORBIDDEN_KEYS.has(key)) continue;
    const existingValue = result[key];

    if (isRecord(existingValue) && isRecord(desiredValue)) {
      result[key] = mergePatch(existingValue, desiredValue);
    } else {
      result[key] = structuredClone(desiredValue);
    }
  }

  return result;
};

export const hasDrift = (
  current: Record<string, unknown>,
  merged: Record<string, unknown>,
): boolean => !isDeepStrictEqual(current, merged);

export const computeRecordPatch = (
  current: Record<string, unknown>,
  desired: Record<string, unknown>,
): { drifted: boolean; merged: Record<string, unknown> } => {
  const merged = mergePatch(current, desired);
  return { drifted: hasDrift(current, merged), merged };
};

export const normalizeMediaPath = (raw: string): string =>
  stripTrailingSlashes(raw.trim(), 1);

export const diffMediaPaths = (
  currentPaths: readonly string[],
  desiredPaths: readonly string[],
): { toAdd: string[]; toRemove: string[] } => {
  const currentNorm = new Set(
    currentPaths.map((entry) => normalizeMediaPath(entry)),
  );

  const desiredNorm = new Set(
    desiredPaths.map((entry) => normalizeMediaPath(entry)),
  );

  const seenAdded = new Set<string>();
  const toAdd: string[] = [];

  for (const raw of desiredPaths) {
    const normalized = normalizeMediaPath(raw);

    if (currentNorm.has(normalized) || seenAdded.has(normalized)) {
      continue;
    }

    seenAdded.add(normalized);
    toAdd.push(normalized);
  }

  const toRemove = currentPaths.filter(
    (raw) => !desiredNorm.has(normalizeMediaPath(raw)),
  );

  return { toAdd, toRemove };
};

export const normalizeGuid = (value: string): string =>
  value.trim().toLowerCase().replaceAll("-", "");

const toStrictGuidSet = (values: readonly unknown[]): null | Set<string> => {
  const set = new Set<string>();

  for (const entry of values) {
    if (typeof entry !== "string") return null;
    const normalized = normalizeGuid(entry);
    if (set.has(normalized)) return null;
    set.add(normalized);
  }

  return set;
};

// Strict set equality over distinct GUID strings (ignoring case and dashes).
// Rejects non-string or duplicate entries so corrupted arrays trigger repair.
export const isSameGuidSet = (
  left: readonly unknown[],
  right: readonly unknown[],
): boolean => {
  const leftSet = toStrictGuidSet(left);
  const rightSet = toStrictGuidSet(right);

  if (leftSet === null || rightSet === null || leftSet.size !== rightSet.size) {
    return false;
  }

  for (const id of leftSet) {
    if (!rightSet.has(id)) return false;
  }

  return true;
};
