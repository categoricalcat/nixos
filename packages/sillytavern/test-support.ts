import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

export const withWorkdir = <T>(
  prefix: string,
  run: (directory: string) => T,
): T => {
  const directory = mkdtempSync(path.join(tmpdir(), prefix));

  try {
    return run(directory);
  } finally {
    rmSync(directory, { force: true, recursive: true });
  }
};
