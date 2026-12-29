import { readFileSync } from "node:fs";
import path from "node:path";

import { fromThrowable } from "./outcome.ts";

export const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

export const asRecords = (value: unknown): Record<string, unknown>[] =>
  Array.isArray(value) ? value.filter((item) => isRecord(item)) : [];

export const stripLeadingSlashes = (value: string): string => {
  let start = 0;
  while (start < value.length && value[start] === "/") start += 1;
  return value.slice(start);
};

export const stripTrailingSlashes = (value: string, minLength = 0): string => {
  let end = value.length;
  while (end > minLength && value[end - 1] === "/") end -= 1;
  return value.slice(0, end);
};

const extractKeyValue = (
  raw: string,
  filePath: string,
  keyName: string,
): string => {
  const prefix = `${keyName}=`;

  for (const line of raw.split("\n")) {
    const clean = line.endsWith("\r") ? line.slice(0, -1) : line;
    if (!clean.startsWith(prefix)) continue;

    const value = clean.slice(prefix.length);
    if (value === "") throw new Error(`empty ${keyName} in ${filePath}`);
    return value;
  }

  throw new Error(`missing ${keyName}= entry in ${filePath}`);
};

const stripSingleLineEnding = (raw: string, filePath: string): string => {
  let value = raw;
  if (value.endsWith("\n")) value = value.slice(0, -1);
  if (value.endsWith("\r")) value = value.slice(0, -1);

  if (value === "" || value.includes("\n") || value.includes("\r")) {
    throw new Error(`invalid single-line credential: ${filePath}`);
  }

  return value;
};

// Read a systemd LoadCredential file: either a single-line raw secret or a
// key=value credentials file (such as samba/credentials/yi).
export const readSecretFile = (filePath: string, keyName?: string): string => {
  const file = fromThrowable(() => readFileSync(filePath, "utf8"));
  if (!file.ok) throw new Error(`missing credential file: ${filePath}`);

  return keyName === undefined
    ? stripSingleLineEnding(file.value, filePath)
    : extractKeyValue(file.value, filePath, keyName);
};

export const readCredential = (
  credentialsDirectory: string,
  name: string,
  keyName?: string,
): string => readSecretFile(path.join(credentialsDirectory, name), keyName);
