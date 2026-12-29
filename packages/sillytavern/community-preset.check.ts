// Integration check for community preset merge against evaluated Nix artifacts.

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { writeFileSync } from "node:fs";
import path from "node:path";

import { usage } from "../ts-lib/cli.ts";
import { withWorkdir } from "../ts-lib/fs.ts";
import { decodeJsonFile, Schema } from "../ts-lib/schema.ts";
import { readObjectFile } from "./json.ts";
import { PT_BR_LANG_ID, PT_BR_PRESET_SUFFIX } from "./pt-br-preset.ts";

const EXPECTED_MODELS = [
  "cyrogen-vesper-31b-uncensored",
  "muse-glimmer-1.5",
  "qwen3.5-9b",
  "qwen4-35b-a3b",
  "starry-ocean-12b-uncensored",
] as const;

const compareKeys = (left: string, right: string): number =>
  left.localeCompare(right);

const assertPresetFile = (
  name: string,
  actual: Record<string, unknown>,
  original: Record<string, unknown>,
  source: Record<string, unknown>,
): void => {
  if (name.endsWith(PT_BR_PRESET_SUFFIX)) {
    assert.equal((actual["prompts"] as unknown[]).length, 81);
    assert.deepEqual(
      (actual["prompts"] as unknown[]).slice(0, 80),
      source["prompts"],
    );
    assert.equal(
      (actual["prompts"] as { identifier: string }[]).at(-1)?.identifier,
      PT_BR_LANG_ID,
    );
    assert.equal((original["prompts"] as unknown[]).length, 1);
    assert.equal(
      (original["prompts"] as { identifier: string }[])[0]?.identifier,
      PT_BR_LANG_ID,
    );
    assert.equal(Object.hasOwn(original, "bias_presets"), false);
  } else {
    assert.deepEqual(actual["prompts"], source["prompts"]);
    assert.deepEqual(actual["prompt_order"], source["prompt_order"]);
    assert.equal(Object.hasOwn(original, "prompts"), false);
    assert.equal(Object.hasOwn(original, "prompt_order"), false);
    assert.equal(Object.hasOwn(original, "bias_presets"), false);

    for (const [key, value] of Object.entries(original)) {
      assert.deepEqual(actual[key], value);
    }
  }

  assert.deepEqual(actual["extensions"], source["extensions"]);
  assert.equal(actual["bias_preset_selected"], source["bias_preset_selected"]);
};

const main = (): void => {
  const [baseFile, biasFile, overlayFile, presetsFile, nixPresetsFile] =
    process.argv.slice(2);

  if (
    baseFile === undefined ||
    biasFile === undefined ||
    overlayFile === undefined ||
    presetsFile === undefined ||
    nixPresetsFile === undefined
  ) {
    usage(
      "usage: community-preset.check.ts <upstream-preset> <upstream-bias> <overlay> <presets> <nix-presets>",
    );
    return;
  }

  const source = readObjectFile(baseFile, "community preset");
  const bias = decodeJsonFile(Schema.Unknown, biasFile, "community bias");
  const overlay = readObjectFile(overlayFile, "overlay");
  const presets = readObjectFile(presetsFile, "presets");
  const nixPresets = readObjectFile(nixPresetsFile, "nix presets");
  const settings = overlay["oai_settings"] as Record<string, unknown>;

  const ptBr = overlay["ptBrOaiSettings"] as {
    prompt_order: { order: { identifier: string }[] }[];
    prompts: {
      content: string;
      enabled: boolean;
      identifier: string;
      injection_position: number;
    }[];
  };

  assert.ok(Array.isArray(bias));
  assert.deepEqual(settings["prompts"], source["prompts"]);
  assert.equal((settings["prompts"] as unknown[]).length, 80);
  assert.deepEqual(settings["prompt_order"], source["prompt_order"]);
  assert.deepEqual(settings["extensions"], source["extensions"]);
  assert.equal(settings["names_behavior"], source["names_behavior"]);
  assert.equal(
    settings["bias_preset_selected"],
    source["bias_preset_selected"],
  );
  assert.deepEqual(
    (settings["bias_presets"] as Record<string, unknown>)[
      String(source["bias_preset_selected"])
    ],
    bias,
  );
  assert.equal(bias.length, 145);
  assert.equal(ptBr.prompts.length, 81);
  assert.equal(ptBr.prompts.at(-1)?.identifier, PT_BR_LANG_ID);
  assert.equal(
    ptBr.prompts.at(-1)?.content,
    "Reply in Brazilian Portuguese (pt-BR).",
  );
  assert.equal(ptBr.prompts.at(-1)?.enabled, true);
  assert.equal(ptBr.prompts.at(-1)?.injection_position, 1);
  assert.deepEqual(ptBr.prompts.slice(0, 80), source["prompts"]);

  for (const entry of ptBr.prompt_order) {
    const ids = entry.order.map((item) => item.identifier);
    const index = ids.indexOf(PT_BR_LANG_ID);

    if (ids.includes("3b610e25-2bce-443b-b4e6-2069c22adf73")) {
      assert.equal(ids[index + 1], "3b610e25-2bce-443b-b4e6-2069c22adf73");
    } else {
      assert.equal(ids[index - 1], "chatHistory");
    }
  }

  const expectedPresetNames = EXPECTED_MODELS.flatMap((model) => [
    `Nix - ${model}`,
    `Nix - ${model}${PT_BR_PRESET_SUFFIX}`,
  ]).toSorted(compareKeys);

  assert.deepEqual(
    Object.keys(presets).toSorted(compareKeys),
    expectedPresetNames,
  );
  assert.deepEqual(
    Object.keys(nixPresets).toSorted(compareKeys),
    expectedPresetNames,
  );

  for (const [name, presetFile] of Object.entries(presets)) {
    const actual = readObjectFile(String(presetFile), name);
    const original = readObjectFile(String(nixPresets[name]), `${name} nix`);
    assertPresetFile(name, actual, original, source);
  }

  for (const suffix of ["", PT_BR_PRESET_SUFFIX]) {
    const muse = readObjectFile(
      String(presets[`Nix - muse-glimmer-1.5${suffix}`]),
      `muse${suffix}`,
    );

    assert.equal(muse["openai_max_context"], 65_536);
    assert.equal(muse["openai_max_tokens"], 16_384);
    assert.equal(muse["temperature"], 1);
    assert.equal(muse["top_p"], 0.95);
    assert.equal(muse["top_k"], 64);
    assert.equal(muse["min_p"], 0);
    assert.equal(muse["reasoning_effort"], "high");
    assert.equal(muse["show_thoughts"], true);
    assert.equal(muse["custom_prompt_post_processing"], "semi_tools");
    assert.equal(
      muse["custom_include_body"],
      "top_k: 64\nmin_p: 0.0\nrepeat_penalty: 1",
    );
  }

  withWorkdir("st-community-check-", (work) => {
    const write = (name: string, value: unknown) => {
      const file = path.join(work, name);
      writeFileSync(
        file,
        typeof value === "string" ? value : JSON.stringify(value),
      );
      return file;
    };

    const overlayPath = write("overlay.json", {});

    const presetPath = write("preset.json", {
      bias_preset_selected: "Community",
      prompt_order: [],
      prompts: [],
    });

    const entries = [{ id: "one", text: "example", value: -100 }];

    for (const invalid of [
      "",
      "null",
      "{}",
      "[{}]",
      '[{"text":"example","value":101}]',
      `${JSON.stringify(entries)}\n[]`,
    ]) {
      const biasPath = write("bad-bias.json", invalid);

      const result = spawnSync(
        process.execPath,
        [
          path.join(import.meta.dirname, "community-preset.ts"),
          overlayPath,
          presetPath,
          biasPath,
        ],
        { encoding: "utf8" },
      );

      assert.notEqual(result.status, 0);
    }
  });
};

main();
