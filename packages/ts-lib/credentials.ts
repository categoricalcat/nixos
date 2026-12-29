// Single-line and key=value systemd LoadCredential readers preserving internal
// spaces while stripping at most one trailing CRLF/LF line ending.

import { readFileSync } from "node:fs";
import path from "node:path";

import { hasErrorCode } from "./guards.ts";
import { Result } from "./outcome.ts";

export interface SecretReadOptions {
  readonly eaccesHint?: string;
  readonly keyName?: string;
  readonly label?: string;
}

export const stripSingleLineEnding = (
  raw: string,
  filePath: string,
  label = filePath,
): string => {
  let value = raw;
  if (value.endsWith("\n")) value = value.slice(0, -1);
  if (value.endsWith("\r")) value = value.slice(0, -1);

  if (value === "" || value.includes("\n") || value.includes("\r")) {
    throw new Error(`invalid single-line credential: ${label}`);
  }

  return value;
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

class CredentialReadError extends Error {}

export const readSecretFile = (
  filePath: string,
  options: SecretReadOptions = {},
): string => {
  const { eaccesHint, keyName, label } = options;
  const read = Result.try(() => readFileSync(filePath, "utf8"));

  if (Result.isFailure(read)) {
    const hint =
      eaccesHint !== undefined && hasErrorCode(read.failure, "EACCES")
        ? eaccesHint
        : "";

    const subject = label === undefined ? filePath : `${label}: ${filePath}`;
    throw new CredentialReadError(
      `missing credential file (${subject})${hint}`,
      {
        cause: read.failure,
      },
    );
  }

  return keyName === undefined
    ? stripSingleLineEnding(read.success, filePath, label)
    : extractKeyValue(read.success, filePath, keyName);
};

export const readCredential = (
  credentialsDirectory: string,
  name: string,
  options: SecretReadOptions = {},
): string =>
  readSecretFile(path.join(credentialsDirectory, name), {
    ...options,
    label: options.label ?? name,
  });

export const loadCredentials = (
  credentialsDirectory: string,
  names: readonly string[],
): Record<string, string> => {
  const keys: Record<string, string> = {};

  for (const name of names) {
    const key = Result.try(() => readCredential(credentialsDirectory, name));

    if (Result.isFailure(key)) {
      throw new Error(
        key.failure instanceof CredentialReadError
          ? `missing credential: ${name}`
          : `invalid credential for ${name}`,
      );
    }

    keys[name] = key.success;
  }

  return keys;
};

export const mustKey = (
  keys: Readonly<Record<string, string>>,
  name: string,
): string => {
  const key = keys[name];
  if (key === undefined) throw new Error(`missing credential: ${name}`);
  return key;
};
