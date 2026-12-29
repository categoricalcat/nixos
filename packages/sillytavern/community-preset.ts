// Project a community chat-completion preset onto Nix-owned sampler settings.
// Community keys supply prompts and supported non-connection options; Nix
// keeps transport, samplers, context, and token limits.

import { writeFileSync } from "node:fs";

import { fail, usage } from "./cli.ts";
import { isNonEmptyString, isRecord } from "./guards.ts";
import {
  readJsonFile,
  readObjectFile,
  requireArray,
  stringifyJson,
} from "./json.ts";
import { fromThrowable } from "./outcome.ts";

const COMMUNITY_KEYS = [
  "assistant_impersonation",
  "assistant_prefill",
  "continue_nudge_prompt",
  "continue_postfix",
  "continue_prefill",
  "enable_web_search",
  "extensions",
  "function_calling",
  "group_nudge_prompt",
  "impersonation_prompt",
  "inline_image_quality",
  "n",
  "names_behavior",
  "new_chat_prompt",
  "new_example_chat_prompt",
  "new_group_chat_prompt",
  "personality_format",
  "prompt_order",
  "prompts",
  "request_image_aspect_ratio",
  "request_image_resolution",
  "request_images",
  "scenario_format",
  "seed",
  "send_if_empty",
  "squash_system_messages",
  "use_sysprompt",
  "verbosity",
  "wi_format",
] as const;

const isBuiltInBias = (name: unknown): boolean =>
  name === "Default (none)" || name === "Anti-bond";

const isValidBiasEntry = (entry: unknown): boolean =>
  isRecord(entry) &&
  isNonEmptyString(entry["text"]) &&
  typeof entry["value"] === "number" &&
  entry["value"] >= -100 &&
  entry["value"] <= 100 &&
  (entry["id"] == null || isNonEmptyString(entry["id"]));

const resolveCommunityBias = (
  name: unknown,
  bias: unknown[],
): Record<string, unknown> => {
  if (!isNonEmptyString(name) || isBuiltInBias(name)) {
    throw new Error(
      "community bias requires a nonempty, non-builtin bias_preset_selected",
    );
  }

  if (bias.some((entry) => !isValidBiasEntry(entry))) {
    throw new Error("invalid community bias entry");
  }

  return { [name]: bias };
};

const project = (source: Record<string, unknown>): Record<string, unknown> => {
  const projected: Record<string, unknown> = {};

  for (const key of COMMUNITY_KEYS) {
    if (source[key] != null) projected[key] = source[key];
  }

  return projected;
};

type CommunityPreset = {
  biasSettings: Record<string, unknown>;
  preset: Record<string, unknown>;
};

export const mergeCommunityPreset = (
  overlay: Record<string, unknown>,
  preset: Record<string, unknown>,
  bias: null | unknown[],
): CommunityPreset => {
  if (
    !Array.isArray(preset["prompts"]) ||
    !Array.isArray(preset["prompt_order"])
  ) {
    throw new TypeError(
      "community preset must provide prompts and prompt_order arrays",
    );
  }

  if (bias !== null && !Array.isArray(bias)) {
    throw new TypeError("community bias must contain exactly one JSON array");
  }

  const name = preset["bias_preset_selected"] ?? "";
  const nix = isRecord(overlay["oai_settings"]) ? overlay["oai_settings"] : {};

  const presets = {
    ...(bias !== null && resolveCommunityBias(name, bias)),
    ...(isRecord(nix["bias_presets"]) && nix["bias_presets"]),
  };

  const isSelectable = (key: unknown): boolean =>
    isNonEmptyString(key) &&
    (isBuiltInBias(key) || Array.isArray(presets[key]));

  const selected =
    nix["bias_preset_selected"] ??
    (isSelectable(name) ? name : "Default (none)");

  if (!isSelectable(selected)) {
    throw new Error(
      "Nix bias_preset_selected has no declared or built-in bias preset",
    );
  }

  return {
    biasSettings:
      bias !== null || Object.hasOwn(nix, "bias_presets")
        ? { bias_presets: presets }
        : {},
    preset: {
      ...project(preset),
      ...project(nix),
      bias_preset_selected: selected,
    },
  };
};

if (import.meta.main) {
  const [overlayFile, presetFile, biasFile] = process.argv.slice(2);

  if (
    overlayFile !== undefined &&
    presetFile !== undefined &&
    (process.argv.length === 4 || process.argv.length === 5)
  ) {
    const outcome = fromThrowable(() => {
      const bias =
        biasFile === undefined
          ? null
          : requireArray(
              readJsonFile(biasFile, "community bias"),
              "community bias",
            );

      const merged = mergeCommunityPreset(
        readObjectFile(overlayFile, "overlay"),
        readObjectFile(presetFile, "community preset"),
        bias,
      );

      writeFileSync(1, stringifyJson(merged));
    });

    if (!outcome.ok) {
      fail("sillytavern-community-preset", outcome.error);
    }
  } else {
    usage(
      `usage: ${process.argv[1] ?? "sillytavern-community-preset"} <overlay.json> <community-preset.json> [bias.json]`,
    );
  }
}
