// Prepend the Nix theme-font block to SillyTavern's mutable user.css.
// A previous block is replaced; every other line is kept.

import { existsSync, readFileSync } from "node:fs";

import { fail, usage } from "./cli.ts";
import { writeFileAtomic } from "./json.ts";
import { fromThrowable } from "./outcome.ts";

const splitLines = (text: string): string[] => {
  if (text === "") return [];
  const lines = text.split("\n");
  if (text.endsWith("\n")) lines.pop();
  return lines;
};

const stripThemeBlock = (block: string, current: string): string => {
  const blockLines = splitLines(block);

  if (blockLines.length === 0) {
    throw new Error("theme-font block is empty");
  }

  const start = blockLines[0];
  const end = blockLines.at(-1);
  const kept: string[] = [];
  let isSkip = false;

  for (const line of splitLines(current)) {
    if (line === start) {
      if (isSkip) {
        throw new Error("incomplete theme-font block");
      }

      isSkip = true;
      continue;
    }

    if (isSkip && line === end) {
      isSkip = false;
      continue;
    }

    if (!isSkip) kept.push(line);
  }

  if (isSkip) {
    throw new Error("incomplete theme-font block");
  }

  return kept.length === 0 ? "" : `${kept.join("\n")}\n`;
};

const renderThemeCss = (block: string, current: null | string): string =>
  current === null
    ? `${block}/* Put custom styles here. */\n`
    : `${block}${stripThemeBlock(block, current)}`;

const run = (target: string, blockFile: string): void => {
  const block = readFileSync(blockFile, "utf8");
  const current = existsSync(target) ? readFileSync(target, "utf8") : null;
  writeFileAtomic(target, renderThemeCss(block, current));
};

if (import.meta.main) {
  const [target, block] = process.argv.slice(2);

  if (
    target !== undefined &&
    block !== undefined &&
    process.argv.length === 4
  ) {
    const outcome = fromThrowable(() => {
      run(target, block);
    });

    if (!outcome.ok) {
      fail("sillytavern-theme-font", outcome.error);
    }
  } else {
    usage(
      `usage: ${process.argv[1] ?? "sillytavern-theme-font"} <user.css> <block.css>`,
    );
  }
}
