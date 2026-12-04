import { readFileSync } from "node:fs";
import path from "node:path";

// systemd LoadCredential files: exactly one line with at most one trailing
// newline pair — a stray newline would become part of the API key and fail
// every request.
export const loadCredentials = (
  credentialsDirectory: string,
  names: readonly string[],
): Record<string, string> => {
  const keys: Record<string, string> = {};

  for (const name of names) {
    let key: string;

    try {
      key = readFileSync(path.join(credentialsDirectory, name), "utf8");
    } catch {
      throw new Error(`missing credential: ${name}`);
    }

    if (key.endsWith("\n")) key = key.slice(0, -1);
    if (key.endsWith("\r")) key = key.slice(0, -1);

    if (key === "" || key.includes("\n") || key.includes("\r")) {
      throw new Error(`invalid credential for ${name}`);
    }

    keys[name] = key;
  }

  return keys;
};

export const mustKey = (keys: Record<string, string>, name: string): string => {
  const key = keys[name];
  if (key === undefined) throw new Error(`missing credential: ${name}`);
  return key;
};
