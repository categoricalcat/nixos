// JSON formatting, canonical serialization, and prototype-safe recursive merge
// and drift helpers shared across reconcilers and caches.

import { isDeepStrictEqual } from "node:util";

import { isRecord } from "./guards.ts";
import { compareCodeUnit } from "./strings.ts";

const FORBIDDEN_KEYS = new Set(["__proto__", "constructor", "prototype"]);

export interface MergeOptions {
  readonly skipUndefined?: boolean;
}

export const stringifyJson = (value: unknown, space = 2): string =>
  `${JSON.stringify(value, null, space)}\n`;

// Recursive plain-object partial merge: clones inputs so callers stay pure,
// replaces arrays/primitives wholesale, and drops prototype-pollution keys.
export const mergePatch = (
  current: Record<string, unknown>,
  desired: Record<string, unknown>,
  options: MergeOptions = {},
): Record<string, unknown> => {
  const { skipUndefined = true } = options;
  const merged: Record<string, unknown> = structuredClone(current);

  for (const [key, desiredValue] of Object.entries(desired)) {
    if (FORBIDDEN_KEYS.has(key)) continue;
    if (skipUndefined && desiredValue === undefined) continue;
    const existingValue = merged[key];

    if (isRecord(existingValue) && isRecord(desiredValue)) {
      merged[key] = mergePatch(existingValue, desiredValue, options);
    } else {
      merged[key] = structuredClone(desiredValue);
    }
  }

  return merged;
};

// jq `*` object semantics over arbitrary JSON values (returns `right` directly
// when either side is not a plain object record).
export const mergeUnknown = (left: unknown, right: unknown): unknown => {
  if (!isRecord(left) || !isRecord(right)) return right;

  const merged: Record<string, unknown> = { ...left };

  for (const [key, value] of Object.entries(right)) {
    if (FORBIDDEN_KEYS.has(key)) continue;

    merged[key] = Object.hasOwn(merged, key)
      ? mergeUnknown(merged[key], value)
      : value;
  }

  return merged;
};

// Populates only missing or nullish slots recursively in place.
export const fillMissing = (
  current: Record<string, unknown>,
  defaults: Record<string, unknown>,
): void => {
  for (const [key, value] of Object.entries(defaults)) {
    if (FORBIDDEN_KEYS.has(key)) continue;

    if (current[key] == null) {
      current[key] = value;
    } else if (isRecord(current[key]) && isRecord(value)) {
      fillMissing(current[key], value);
    }
  }
};

export const hasDrift = (
  current: Record<string, unknown>,
  merged: Record<string, unknown>,
): boolean => !isDeepStrictEqual(current, merged);

export const computeRecordPatch = (
  current: Record<string, unknown>,
  desired: Record<string, unknown>,
  options: MergeOptions = {},
): { drifted: boolean; merged: Record<string, unknown> } => {
  const merged = mergePatch(current, desired, options);
  return { drifted: hasDrift(current, merged), merged };
};

export const canonicalJson = (value: unknown): string => {
  if (Array.isArray(value)) {
    return `[${value.map((entry) => canonicalJson(entry)).join(",")}]`;
  }

  if (isRecord(value)) {
    const entries = Object.keys(value)
      .filter((key) => value[key] !== undefined && Object.hasOwn(value, key))
      .toSorted(compareCodeUnit)
      .map((key) => `${JSON.stringify(key)}:${canonicalJson(value[key])}`);

    return `{${entries.join(",")}}`;
  }

  return JSON.stringify(value) ?? "null";
};
