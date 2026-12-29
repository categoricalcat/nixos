import assert from "node:assert/strict";
import { test } from "node:test";

import { applyCommunityOverlay, mergeModelPreset } from "./preset-build.ts";
import { PT_BR_LANG_ID } from "./pt-br-preset.ts";

const community = {
  biasSettings: {
    bias_presets: {
      Marinara: [{ text: "word", value: 1 }],
    },
  },
  preset: {
    bias_preset_selected: "Marinara",
    names_behavior: -1,
    prompt_order: [{ character_id: 100_000, order: [{ identifier: "main" }] }],
    prompts: [{ identifier: "main" }],
  },
};

test("Nix sampler keys override community preset keys and keep bias entries", () => {
  const merged = mergeModelPreset(community, {
    openai_max_context: 32_768,
    temperature: 0.9,
  });

  assert.equal(merged["temperature"], 0.9);
  assert.equal(merged["openai_max_context"], 32_768);
  assert.deepEqual(merged["prompts"], community.preset.prompts);
  assert.deepEqual(merged["bias_presets"], {
    Marinara: [{ text: "word", value: 1 }],
  });
});

test("overlay JSON gains community oai defaults and pt-BR prompt arrays", () => {
  const overlay = applyCommunityOverlay(
    { main_api: "openai", oai_settings: { temperature: 0.9 } },
    community,
  );

  const oai = overlay["oai_settings"] as Record<string, unknown>;

  const ptBr = overlay["ptBrOaiSettings"] as {
    prompts: { identifier: string }[];
  };

  assert.equal(oai["temperature"], 0.9);
  assert.deepEqual(oai["prompts"], community.preset.prompts);
  assert.equal(ptBr.prompts.at(-1)?.identifier, PT_BR_LANG_ID);
});
