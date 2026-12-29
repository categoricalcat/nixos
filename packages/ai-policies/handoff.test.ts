import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";
import { test } from "node:test";

import { handoff } from "./handoff.ts";

const read = (file: string) =>
  readFileSync(path.join(import.meta.dirname, file), "utf8").trim();

const research = read("prompts/research.md");
const repair = read("prompts/auto-maintenance.md");

test("Git-free maintenance receives complete guidance before the log", () => {
  const text = execFileSync(
    process.execPath,
    ["packages/ai-policies/handoff.ts", "nixos"],
    { encoding: "utf8", input: repair },
  );

  for (const name of ["etiquette", "code-quality", "verbosity", "nixos"]) {
    assert.equal(text.split(read(`${name}/body.md`)).length, 2);
  }

  assert.ok(text.endsWith(repair));
  assert.match(repair, /Git-free/);
  assert.match(repair, /No Git commands/);
  assert.ok(!text.includes(read("fp-check/body.md")));
  assert.ok(!text.includes(read("orchestration/body.md")));
});

test("detached read-only task gets only the selected references once", () => {
  const text = handoff(research, ["fp-check", "fp-check/verification.md"]);
  assert.equal(text.split(read("fp-check/body.md")).length, 2);
  assert.ok(text.includes(read("fp-check/references/verification.md")));
  assert.ok(!text.includes(read("fp-check/references/haskell.md")));
  assert.ok(!text.includes(read("nixos/body.md")));
  assert.ok(!text.includes(read("orchestration/body.md")));
  assert.match(research, /read-only/);
  assert.match(research, /No shell, writes, scratch files/);
});

test("orchestration task skill can be requested explicitly in handoff", () => {
  const text = handoff(research, ["orchestration"]);
  assert.equal(text.split(read("orchestration/body.md")).length, 2);
  assert.ok(!text.includes(read("nixos/body.md")));
});

test("missing handoff or unknown guidance stops before dispatch", () => {
  for (const role of [
    "",
    "# Read the source",
    repair.split("## Stop conditions", 1)[0] ?? "",
  ]) {
    assert.throws(() => handoff(role, ["nixos"]), /Handoff requires/);
  }

  assert.throws(() => handoff(research, ["unknown"]), /Unknown task/);
  assert.throws(() => handoff(research, ["nixos/missing.md"]), /Unlinked/);
});
