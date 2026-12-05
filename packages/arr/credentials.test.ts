import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { test } from "node:test";

import { loadCredentials } from "./credentials.ts";

test("loadCredentials rejects missing, empty, and multiline credentials", () => {
  const temporaryDirectory = mkdtempSync(
    path.join(tmpdir(), "arr-credentials-"),
  );
  const cred = path.join(temporaryDirectory, "prowlarr");

  try {
    assert.throws(() => loadCredentials(temporaryDirectory, ["prowlarr"]), {
      message: "missing credential: prowlarr",
    });

    for (const bad of ["", "\n", "a\nb\n", "a\rb"]) {
      writeFileSync(cred, bad);
      assert.throws(() => loadCredentials(temporaryDirectory, ["prowlarr"]), {
        message: "invalid credential for prowlarr",
      });
    }

    rmSync(cred);
    assert.throws(() => loadCredentials(temporaryDirectory, ["prowlarr"]), {
      message: "missing credential: prowlarr",
    });
    writeFileSync(cred, "pkey\r\n");
    assert.deepEqual(loadCredentials(temporaryDirectory, ["prowlarr"]), {
      prowlarr: "pkey",
    });
  } finally {
    rmSync(temporaryDirectory, { force: true, recursive: true });
  }
});
