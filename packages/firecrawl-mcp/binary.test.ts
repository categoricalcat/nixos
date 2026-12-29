import assert from "node:assert/strict";
import { test } from "node:test";

import { sandboxArguments, selection } from "./binary.ts";
import { inputLimit } from "./limits.ts";

const hasRun = (list: string[], run: string[]) =>
  list.some((_, start) =>
    run.every((item, offset) => list[start + offset] === item),
  );

const segment = (value: string) => {
  const parsed = selection(value);
  assert.ok(parsed);
  return parsed;
};

const sandbox = {
  limits: "/limits",
  model: "/speech-model",
  processors: "/processors/bin",
  worker: "/worker/extract.ts",
};

test("selection accepts documents, PDF pages and bounded audio windows", () => {
  assert.equal(selection(undefined), null);
  assert.deepEqual(selection("document"), { kind: "document", page: 1 });
  assert.deepEqual(selection("page:11"), {
    kind: "document",
    page: 11,
    pdfOnly: true,
  });
  assert.deepEqual(selection("seconds:10-910"), {
    duration: 900,
    kind: "media",
    start: 10,
  });

  for (const invalid of [
    7,
    "page:0",
    "page:1234567",
    "seconds:1-902",
    "seconds:2-2",
    "seconds:5-1",
  ]) {
    assert.throws(() => selection(invalid), String(invalid));
  }
});

test("the sandbox mounts the store read-only and the speech model only for media", () => {
  const documentArguments = sandboxArguments(segment("document"), sandbox);
  const mediaArguments = sandboxArguments(segment("seconds:0-30"), sandbox);

  for (const arguments_ of [documentArguments, mediaArguments]) {
    assert.ok(
      hasRun(arguments_, [
        "--unshare-all",
        "--die-with-parent",
        "--new-session",
        "--clearenv",
      ]),
    );
    assert.ok(hasRun(arguments_, ["--ro-bind", "/nix/store", "/nix/store"]));
    assert.ok(hasRun(arguments_, ["--setenv", "PATH", sandbox.processors]));
  }

  assert.equal(documentArguments.includes(sandbox.model), false);
  assert.ok(hasRun(mediaArguments, ["--ro-bind", sandbox.model, "/model"]));
  assert.equal(
    sandboxArguments(segment("seconds:0-30"), {
      ...sandbox,
      model: undefined,
    }).includes("/model"),
    false,
  );
});

test("the worker limits admit the largest accepted input", () => {
  const chosen = segment("page:11");
  const arguments_ = sandboxArguments(chosen, sandbox);
  assert.ok(arguments_.includes(`--fsize=${inputLimit(true)}`));
  const command = arguments_.slice(arguments_.indexOf("--") + 1);
  assert.equal(command[0], process.execPath);
  assert.deepEqual(JSON.parse(command.at(-1) ?? ""), chosen);
});
