import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFileSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";

import { usage } from "../ts-lib/cli.ts";
import { withWorkdir } from "../ts-lib/fs.ts";

const main = (): void => {
  const [bin, blockFile] = process.argv.slice(2);

  if (bin === undefined || blockFile === undefined) {
    usage("usage: theme-font.check.ts <theme-font-bin> <block.css>");
    return;
  }

  const block = readFileSync(blockFile, "utf8");

  withWorkdir("st-theme-check-", (work) => {
    const css = path.join(work, "_css", "user.css");

    const run = () => {
      const result = spawnSync(bin, [css, blockFile], { encoding: "utf8" });
      assert.equal(result.status, 0, result.stderr);
    };

    run();
    assert.equal(statSync(path.dirname(css)).mode & 0o777, 0o700);
    assert.equal(statSync(css).mode & 0o777, 0o600);
    assert.equal(
      readFileSync(css, "utf8"),
      `${block}/* Put custom styles here. */\n`,
    );

    const custom =
      "/* Put custom styles here. */\nbody { color: red; }\n\np { margin: 0; }\n";

    const lines = block.trimEnd().split("\n");
    const oldBlock = `${lines[0]}\n@font-face { font-family: "Old"; }\n${lines.at(-1)}\n`;
    writeFileSync(css, `${oldBlock}${custom}${block}${oldBlock}`);
    run();
    assert.equal(readFileSync(css, "utf8"), `${block}${custom}`);
    run();
    assert.equal(readFileSync(css, "utf8"), `${block}${custom}`);

    const start = `${lines[0]}\n`;
    writeFileSync(css, `${start}${custom}`);
    const failed = spawnSync(bin, [css, blockFile], { encoding: "utf8" });
    assert.notEqual(failed.status, 0);
    assert.equal(readFileSync(css, "utf8"), `${start}${custom}`);
  });
};

main();
