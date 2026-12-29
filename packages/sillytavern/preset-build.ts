// Build-time merges that used to be jq runCommands: stamp a community preset
// onto a Nix per-model preset, and fold community defaults into overlay JSON.

import { writeFileSync } from "node:fs";

import { fail, usage } from "./cli.ts";
import { isRecord } from "./guards.ts";
import { readObjectFile, stringifyJson } from "./json.ts";
import { fromThrowable } from "./outcome.ts";
import { injectPtBr } from "./pt-br-preset.ts";

export const mergeModelPreset = (
  community: Record<string, unknown>,
  nixPreset: Record<string, unknown>,
): Record<string, unknown> => {
  const preset = isRecord(community["preset"]) ? community["preset"] : {};
  const selected = preset["bias_preset_selected"];

  const biasSettings = isRecord(community["biasSettings"])
    ? community["biasSettings"]
    : {};

  const biasPresets = isRecord(biasSettings["bias_presets"])
    ? biasSettings["bias_presets"]
    : {};

  const selectedKey =
    typeof selected === "string" || typeof selected === "number"
      ? String(selected)
      : null;

  const entries =
    selectedKey === null ? null : (biasPresets[selectedKey] ?? null);

  return {
    ...preset,
    ...nixPreset,
    ...(selectedKey !== null &&
      entries != null && {
        bias_presets: {
          [selectedKey]: entries,
        },
      }),
  };
};

export const applyCommunityOverlay = (
  overlay: Record<string, unknown>,
  community: Record<string, unknown>,
): Record<string, unknown> => {
  const preset = isRecord(community["preset"]) ? community["preset"] : {};

  const biasSettings = isRecord(community["biasSettings"])
    ? community["biasSettings"]
    : {};

  const ptBr = injectPtBr(preset);
  const oai = isRecord(overlay["oai_settings"]) ? overlay["oai_settings"] : {};

  return {
    ...overlay,
    oai_settings: { ...oai, ...preset, ...biasSettings },
    ptBrOaiSettings: {
      prompt_order: ptBr["prompt_order"],
      prompts: ptBr["prompts"],
    },
  };
};

if (import.meta.main) {
  const [command, left, right] = process.argv.slice(2);

  if (
    left !== undefined &&
    right !== undefined &&
    process.argv.length === 5 &&
    (command === "merge" || command === "overlay")
  ) {
    const outcome = fromThrowable(() => {
      const first = readObjectFile(
        left,
        command === "merge" ? "community" : "overlay",
      );

      const second = readObjectFile(
        right,
        command === "merge" ? "nix preset" : "community",
      );

      const merged =
        command === "merge"
          ? mergeModelPreset(first, second)
          : applyCommunityOverlay(first, second);

      writeFileSync(1, stringifyJson(merged));
    });

    if (!outcome.ok) {
      fail("sillytavern-preset-build", outcome.error);
    }
  } else {
    usage(
      `usage: ${process.argv[1] ?? "sillytavern-preset-build"} merge <community.json> <nix-preset.json>\n` +
        `       ${process.argv[1] ?? "sillytavern-preset-build"} overlay <overlay-base.json> <community.json>`,
    );
  }
}
