import { readFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";

import catalog from "./catalog.json" with { type: "json" };

const read = (file: string) =>
  readFileSync(path.join(import.meta.dirname, file), "utf8");

// The maintenance caller needs this even when the refreshed flake cannot evaluate.
export function handoff(role: string, requests: readonly string[]): string {
  const [task, scope] = role.split("\n## Permitted actions\n", 2);
  const [actions, stop] = scope?.split("\n## Stop conditions\n") ?? [];

  if (!task?.trim() || !actions?.trim() || !stop?.trim()) {
    throw new Error(
      "Handoff requires a task, permitted actions and stop conditions",
    );
  }

  const files = new Set(
    Object.keys(catalog.mandatory).map((name) => `${name}/body.md`),
  );

  for (const request of requests) {
    const [name, reference, extra] = request.split("/", 3);

    if (!name || extra !== undefined || !Object.hasOwn(catalog.tasks, name)) {
      throw new Error(`Unknown task guidance: ${request}`);
    }

    const body = `${name}/body.md`;
    files.add(body);
    if (reference === undefined) continue;

    if (!read(body).includes(`](references/${reference})`)) {
      throw new Error(`Unlinked reference: ${request}`);
    }

    files.add(`${name}/references/${reference}`);
  }

  const sections = [...files].map((file) => {
    const text = read(file).trim();
    if (!text) throw new Error(`Missing guidance: ${file}`);
    return text;
  });

  return [...sections, role.trim()].join("\n\n");
}

if (import.meta.main) {
  process.stdout.write(handoff(readFileSync(0, "utf8"), process.argv.slice(2)));
}
