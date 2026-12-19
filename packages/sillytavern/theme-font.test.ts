import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFileSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";

import { withWorkdir } from "./test-support.ts";

const script = path.join(import.meta.dirname, "theme-font.ts");
const block = "/* nix-theme-font:start */\nface\n/* nix-theme-font:end */\n";

const run = (css: string, blockFile: string) =>
  spawnSync(process.execPath, [script, css, blockFile], { encoding: "utf8" });

test("seeds, replaces, and stays idempotent", () => {
  withWorkdir("st-theme-font-", (work) => {
    const css = path.join(work, "_css", "user.css");
    const blockFile = path.join(work, "block.css");
    writeFileSync(blockFile, block);

    assert.equal(run(css, blockFile).status, 0);
    assert.equal(statSync(path.dirname(css)).mode & 0o777, 0o700);
    assert.equal(statSync(css).mode & 0o777, 0o600);
    assert.equal(
      readFileSync(css, "utf8"),
      `${block}/* Put custom styles here. */\n`,
    );

    writeFileSync(
      css,
      `${block}body { color: red; }\n${block}/* nix-theme-font:start */\nold\n/* nix-theme-font:end */\n`,
    );
    assert.equal(run(css, blockFile).status, 0);
    assert.equal(readFileSync(css, "utf8"), `${block}body { color: red; }\n`);
    assert.equal(run(css, blockFile).status, 0);
    assert.equal(readFileSync(css, "utf8"), `${block}body { color: red; }\n`);
  });
});

test("refuses an unterminated block and leaves the file unchanged", () => {
  withWorkdir("st-theme-font-bad-", (work) => {
    const css = path.join(work, "user.css");
    const blockFile = path.join(work, "block.css");
    const broken = "/* nix-theme-font:start */\nbody { color: red; }\n";
    writeFileSync(blockFile, block);
    writeFileSync(css, broken);
    assert.notEqual(run(css, blockFile).status, 0);
    assert.equal(readFileSync(css, "utf8"), broken);
  });
});
