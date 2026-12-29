import assert from "node:assert/strict";
import { test } from "node:test";

import { mergeCommunityPreset } from "./community-preset.ts";

const preset = {
  bias_preset_selected: "Community",
  custom_exclude_body: "[max_tokens]",
  custom_url: "https://example.invalid",
  names_behavior: -1,
  prompt_order: [],
  prompts: [],
  temperature: 7,
};

const entries = [{ id: "one", text: "example", value: -100 }];

test("Nix bias selection and presets override community values", () => {
  const merged = mergeCommunityPreset(
    {
      oai_settings: {
        bias_preset_selected: "Local",
        bias_presets: {
          Community: [{ text: "override", value: 1 }],
          Local: [],
        },
        names_behavior: 1,
      },
    },
    preset,
    entries,
  );

  assert.deepEqual(merged.preset, {
    bias_preset_selected: "Local",
    names_behavior: 1,
    prompt_order: [],
    prompts: [],
  });
  assert.deepEqual(merged.biasSettings["bias_presets"], {
    Community: [{ text: "override", value: 1 }],
    Local: [],
  });
});

test("falls back to Default (none) without community bias", () => {
  const merged = mergeCommunityPreset({}, preset, null);
  assert.equal(merged.preset["bias_preset_selected"], "Default (none)");
  assert.deepEqual(merged.biasSettings, {});
});

test("rejects invalid community presets and bias arrays", () => {
  for (const invalid of [null, [], {}, { prompt_order: {}, prompts: [] }]) {
    assert.throws(() =>
      mergeCommunityPreset({}, invalid as Record<string, unknown>, null),
    );
  }

  for (const invalid of [{}, [{}], [{ text: "example", value: 101 }]]) {
    assert.throws(() => mergeCommunityPreset({}, preset, invalid as unknown[]));
  }

  assert.throws(() =>
    mergeCommunityPreset({}, { prompt_order: [], prompts: [] }, entries),
  );
});
