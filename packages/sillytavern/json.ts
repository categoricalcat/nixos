// JSON validation, atomic private-file writes, and object-merge helpers.
// Invariants (checked by settings-overlay.test.ts and settings-overlay.check.ts):
// - mergeJq mirrors jq's `*`: plain objects merge recursively; arrays and
//   primitives are replaced wholesale by the right-hand side.
// - fillMissing populates only null/undefined slots recursively on plain objects.

import { randomBytes } from "node:crypto";
import {
  chmodSync,
  mkdirSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import path from "node:path";

import { isRecord } from "./guards.ts";
import { fromThrowable } from "./outcome.ts";

export const parseJson = (text: string, label: string): unknown => {
  const parsed = fromThrowable(() => JSON.parse(text) as unknown);

  if (!parsed.ok) {
    throw new Error(`${label} must contain exactly one JSON value`);
  }

  return parsed.value;
};

export const readJsonFile = (file: string, label: string): unknown =>
  parseJson(readFileSync(file, "utf8"), label);

export const requireObject = (
  value: unknown,
  label: string,
): Record<string, unknown> => {
  if (!isRecord(value)) {
    throw new Error(`${label} must contain exactly one JSON object`);
  }

  return value;
};

export const requireArray = (value: unknown, label: string): unknown[] => {
  if (!Array.isArray(value)) {
    throw new TypeError(`${label} must contain exactly one JSON array`);
  }

  return value;
};

export const readObjectFile = (
  file: string,
  label: string,
): Record<string, unknown> => requireObject(readJsonFile(file, label), label);

export const stringifyJson = (value: unknown): string =>
  `${JSON.stringify(value, null, 2)}\n`;

export const mergeJq = (left: unknown, right: unknown): unknown => {
  if (!isRecord(left) || !isRecord(right)) return right;

  const merged: Record<string, unknown> = { ...left };

  for (const [key, value] of Object.entries(right)) {
    merged[key] = Object.hasOwn(merged, key)
      ? mergeJq(merged[key], value)
      : value;
  }

  return merged;
};

export const fillMissing = (
  current: Record<string, unknown>,
  defaults: Record<string, unknown>,
): void => {
  for (const [key, value] of Object.entries(defaults)) {
    if (current[key] == null) {
      current[key] = value;
    } else if (isRecord(current[key]) && isRecord(value)) {
      fillMissing(current[key], value);
    }
  }
};

export const writeFileAtomic = (target: string, content: string): void => {
  const targetDirectory = path.dirname(target);
  mkdirSync(targetDirectory, { mode: 0o700, recursive: true });
  chmodSync(targetDirectory, 0o700);

  const temporary = path.join(
    targetDirectory,
    `.${path.basename(target)}.${randomBytes(6).toString("hex")}`,
  );

  const outcome = fromThrowable(() => {
    writeFileSync(temporary, content, { flag: "wx", mode: 0o600 });
    chmodSync(temporary, 0o600);
    renameSync(temporary, target);
  });

  if (outcome.ok) {
    return;
  }

  fromThrowable(() => {
    rmSync(temporary, { force: true });
  });
  throw outcome.error;
};
