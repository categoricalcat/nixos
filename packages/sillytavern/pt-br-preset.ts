// Inject the Nix pt-BR language prompt into a chat-completion preset.
// Used for `(pt-BR)` preset files and, when a community preset is absent,
// for live oai_settings while a pt-BR Nix profile is selected.

import { writeFileSync } from "node:fs";

import { fail, usage } from "./cli.ts";
import { isRecord } from "./guards.ts";
import { readObjectFile, stringifyJson } from "./json.ts";
import { fromThrowable } from "./outcome.ts";

export const PT_BR_PRESET_SUFFIX = " (pt-BR)";
export const PT_BR_LANG_ID = "nix-pt-br-language";

const langPrompt = {
  content: "Reply in Brazilian Portuguese (pt-BR).",
  enabled: true,
  forbid_overrides: false,
  identifier: PT_BR_LANG_ID,
  injection_depth: 0,
  injection_order: 100,
  injection_position: 1,
  injection_trigger: [] as unknown[],
  marker: false,
  name: "Nix pt-BR",
  role: "system",
  system_prompt: false,
};

const langOrder = { enabled: true, identifier: PT_BR_LANG_ID };

const identifierOf = (value: unknown): unknown =>
  isRecord(value) ? value["identifier"] : undefined;

const insertLang = (order: unknown[], finalId: unknown): unknown[] => {
  if (order.some((entry) => identifierOf(entry) === PT_BR_LANG_ID)) {
    return order;
  }

  const ids = order.map((entry) => identifierOf(entry));
  const final = finalId == null ? -1 : ids.indexOf(finalId);

  if (final !== -1) {
    return [...order.slice(0, final), langOrder, ...order.slice(final)];
  }

  const history = ids.indexOf("chatHistory");

  if (history !== -1) {
    return [
      ...order.slice(0, history + 1),
      langOrder,
      ...order.slice(history + 1),
    ];
  }

  return [...order, langOrder];
};

export const injectPtBr = (
  preset: Record<string, unknown>,
): Record<string, unknown> => {
  const prompts = Array.isArray(preset["prompts"]) ? preset["prompts"] : [];

  const finalPrompt = prompts.find(
    (prompt) => isRecord(prompt) && prompt["name"] === "| Final Instructions",
  );

  const finalId = isRecord(finalPrompt)
    ? (finalPrompt["identifier"] ?? null)
    : null;

  const nextPrompts = prompts.some(
    (prompt) => identifierOf(prompt) === PT_BR_LANG_ID,
  )
    ? prompts
    : [...prompts, langPrompt];

  const promptOrder = preset["prompt_order"];

  const nextOrder =
    Array.isArray(promptOrder) && promptOrder.length > 0
      ? promptOrder.map((entry) => {
          if (!isRecord(entry) || !Array.isArray(entry["order"])) {
            throw new Error("prompt_order entries must contain an order array");
          }

          return { ...entry, order: insertLang(entry["order"], finalId) };
        })
      : [
          { character_id: 100_000, order: [langOrder] },
          { character_id: 100_001, order: [langOrder] },
        ];

  return { ...preset, prompt_order: nextOrder, prompts: nextPrompts };
};

if (import.meta.main) {
  const [file] = process.argv.slice(2);

  if (file !== undefined && process.argv.length === 3) {
    const outcome = fromThrowable(() => {
      const next = injectPtBr(readObjectFile(file, "preset"));
      writeFileSync(1, stringifyJson(next));
    });

    if (!outcome.ok) {
      fail("sillytavern-pt-br-preset", outcome.error);
    }
  } else {
    usage(
      `usage: ${process.argv[1] ?? "sillytavern-pt-br-preset"} <preset.json>`,
    );
  }
}
