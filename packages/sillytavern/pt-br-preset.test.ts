import assert from "node:assert/strict";
import { test } from "node:test";

import { injectPtBr, PT_BR_LANG_ID } from "./pt-br-preset.ts";

test("appends the language prompt and seeds default prompt_order", () => {
  const injected = injectPtBr({ temperature: 0.9 });

  const prompts = injected["prompts"] as {
    content: string;
    identifier: string;
  }[];

  assert.equal(prompts.length, 1);
  assert.equal(prompts[0]?.identifier, PT_BR_LANG_ID);
  assert.equal(prompts[0]?.content, "Reply in Brazilian Portuguese (pt-BR).");
  assert.equal((injected["prompt_order"] as unknown[]).length, 2);
});

test("inserts before Final Instructions and stays idempotent", () => {
  const preset = {
    prompt_order: [
      {
        character_id: 100_000,
        order: [{ identifier: "chatHistory" }, { identifier: "final" }],
      },
    ],
    prompts: [
      { identifier: "chatHistory", name: "Chat History" },
      { identifier: "final", name: "| Final Instructions" },
    ],
  };

  const once = injectPtBr(preset);
  const twice = injectPtBr(once);

  const order = (
    (once["prompt_order"] as { order: { identifier: string }[] }[])[0]?.order ??
    []
  ).map((entry) => entry.identifier);

  assert.deepEqual(order, ["chatHistory", PT_BR_LANG_ID, "final"]);
  assert.deepEqual(twice, once);
});
