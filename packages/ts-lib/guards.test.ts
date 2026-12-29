import assert from "node:assert/strict";
import { describe, it, mock } from "node:test";

import { execFileWithStdin, fail, runCli, usage } from "./cli.ts";
import {
  asRecords,
  hasErrorCode,
  isNonBlankString,
  isNonEmptyString,
  isRecord,
  isStringArray,
  ownEntry,
} from "./guards.ts";
import {
  compareCodeUnit,
  stripLeadingSlashes,
  stripTrailingSlashes,
} from "./strings.ts";
import { captureLogs, mulberry32, shuffle } from "./test-support.ts";

describe("guards, strings, cli, and test-support helpers", () => {
  it("validates records, strings, own entries, and error codes", () => {
    assert.equal(isRecord({ a: 1 }), true);
    assert.equal(isRecord(null), false);
    assert.equal(isRecord([]), false);
    assert.equal(isNonEmptyString(" "), true);
    assert.equal(isNonEmptyString(""), false);
    assert.equal(isNonBlankString(" x "), true);
    assert.equal(isNonBlankString(" ".repeat(3)), false);
    assert.equal(isStringArray(["a", "b"]), true);
    assert.equal(isStringArray(["a", 1]), false);
    assert.deepEqual(asRecords([1, { a: 1 }, null, [], { b: 2 }]), [
      { a: 1 },
      { b: 2 },
    ]);

    const table: Record<string, number> = { hit: 7 };
    assert.equal(ownEntry(table, "hit"), 7);
    assert.equal(ownEntry(table, "toString"), undefined);
    assert.equal(hasErrorCode({ code: "ENOENT" }, "ENOENT"), true);
    assert.equal(hasErrorCode(new Error("x"), "ENOENT"), false);
  });

  it("normalizes slashes and sorts deterministically by code unit", () => {
    assert.equal(stripTrailingSlashes("/a/b///"), "/a/b");
    assert.equal(stripTrailingSlashes("///", 1), "/");
    assert.equal(stripTrailingSlashes("///"), "");
    assert.equal(stripLeadingSlashes("///a/b/"), "a/b/");

    const sorted = ["b", "A", "a", "Z"].toSorted(compareCodeUnit);
    assert.deepEqual(sorted, ["A", "Z", "a", "b"]);
  });

  it("pipes input privately and replaces child diagnostics on failure", async () => {
    const echo =
      'const fs = require("node:fs"); const data = fs.readFileSync(0);';

    const run = (script: string) =>
      execFileWithStdin(
        process.execPath,
        ["-e", echo + script],
        Buffer.from("fixture"),
        { timeout: 5000 },
        "worker failed",
      );

    assert.equal(await run("fs.writeFileSync(1, data)"), "fixture");
    await assert.rejects(
      run("fs.writeFileSync(2, data); process.exitCode = 1"),
      { message: "worker failed" },
    );
  });

  it("sets CLI exit codes without leaking into test process exitCode", async () => {
    const errors: string[] = [];

    const errorMock = mock.method(console, "error", (line: unknown) => {
      errors.push(String(line));
    });

    const previousCode = process.exitCode;

    usage("usage: tool <arg>");
    assert.equal(process.exitCode, 2);

    fail("tool", new Error("bad"));
    assert.equal(process.exitCode, 1);

    process.exitCode = undefined;

    await runCli("tool", () => {
      throw new Error("boom");
    });

    assert.equal(process.exitCode, 1);
    process.exitCode = previousCode;
    errorMock.mock.restore();

    assert.deepEqual(errors, ["usage: tool <arg>", "tool: bad", "tool: boom"]);
  });

  it("provides deterministic PRNG, permutation, and log capture", async () => {
    assert.deepEqual(
      shuffle([1, 2, 3, 4], mulberry32(123)),
      shuffle([1, 2, 3, 4], mulberry32(123)),
    );

    const { lines, result } = await captureLogs(() => {
      console.log("hello", 123);
      return 42;
    });

    assert.equal(result, 42);
    assert.deepEqual(lines, ["hello 123"]);
  });
});
