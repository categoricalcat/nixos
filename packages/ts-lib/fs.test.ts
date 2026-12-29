import assert from "node:assert/strict";
import {
  mkdirSync,
  readdirSync,
  readFileSync,
  statSync,
  writeFileSync,
} from "node:fs";
import path from "node:path";
import { Readable } from "node:stream";
import { describe, it } from "node:test";

import { readStreamBytes, readTextIfExists, writeFileAtomic } from "./fs.ts";
import { withWorkdir } from "./test-support.ts";

describe("fs atomic writes, optional reads, and stream byte reader", () => {
  it("writes files atomically with configurable permissions and cleans temp files on failure", () => {
    withWorkdir("ts-lib-fs-", (directory) => {
      const target = path.join(directory, "nested", "secret.json");
      const nestedDirectory = path.dirname(target);

      writeFileAtomic(target, '{"secret":true}\n', {
        dirMode: 0o700,
        fsync: false,
        mode: 0o600,
      });

      assert.equal(readFileSync(target, "utf8"), '{"secret":true}\n');
      assert.equal(statSync(target).mode & 0o777, 0o600);
      assert.equal(statSync(nestedDirectory).mode & 0o777, 0o700);
      assert.deepEqual(readdirSync(nestedDirectory), ["secret.json"]);

      const conflictDirectory = path.join(directory, "is-a-dir");
      mkdirSync(conflictDirectory);

      assert.throws(() => writeFileAtomic(conflictDirectory, "data"));
      assert.deepEqual(
        readdirSync(directory).filter((name) => name.includes(".tmp.")),
        [],
      );
    });
  });

  it("reads optional files cleanly on ENOENT", () => {
    withWorkdir("ts-lib-read-", (directory) => {
      const present = path.join(directory, "hello.txt");
      const missing = path.join(directory, "missing.txt");
      writeFileSync(present, "hello", "utf8");

      assert.equal(readTextIfExists(present), "hello");
      assert.equal(readTextIfExists(missing), undefined);
    });
  });

  it("collects stream chunks up to the limit and rejects overflow", async () => {
    const ok = await readStreamBytes(
      Readable.from([Buffer.from("ab"), new Uint8Array([99]), "de"]),
      5,
    );

    assert.equal(ok.toString("utf8"), "abcde");

    await assert.rejects(
      () =>
        readStreamBytes(
          Readable.from([Buffer.from("abc"), Buffer.from("def")]),
          5,
        ),
      /input_limit/,
    );
  });
});
