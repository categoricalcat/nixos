import { stripTrailingSlashes } from "../ts-lib/strings.ts";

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
