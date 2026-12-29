import { readFileSync } from "node:fs";
import path from "node:path";

export const readPolicy = (file: string) =>
  readFileSync(path.join(import.meta.dirname, file), "utf8");

export function readProfiles(): Record<string, Record<string, string>> {
  const manifest = process.env["profilesPath"];
  if (!manifest) throw new Error("Expected a Home Manager policy manifest");
  return JSON.parse(readFileSync(manifest, "utf8"));
}
