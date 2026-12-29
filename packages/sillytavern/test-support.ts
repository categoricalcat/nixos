import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

import { withSyncCleanup } from "./outcome.ts";

export const withWorkdir = <T>(
  prefix: string,
  run: (directory: string) => T,
): T => {
  const directory = mkdtempSync(path.join(tmpdir(), prefix));

  return withSyncCleanup(
    () => run(directory),
    () => {
      rmSync(directory, { force: true, recursive: true });
    },
  );
};
