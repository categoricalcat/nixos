import routes from "./routes.js";

type BiasEntry = {
  id?: string;
  text?: string;
  value?: number;
};

type ChatCompletionSettings = {
  bias_preset_selected: string;
  bias_presets: Record<string, BiasEntry[]>;
};

type SillyTavernGlobal = {
  getContext: () => {
    chatCompletionSettings: ChatCompletionSettings;
    eventSource: {
      on: (event: string, listener: (payload: never) => unknown) => void;
    };
    eventTypes: {
      CHAT_COMPLETION_SETTINGS_READY: string;
      OAI_PRESET_CHANGED_BEFORE: string;
    };
    getRequestHeaders: () => Record<string, string>;
  };
};

const fetchBias = async (
  endpoint: string,
  entries: BiasEntry[],
  model: string,
  getRequestHeaders: () => Record<string, string>,
): Promise<Record<string, unknown>> => {
  const reply = await fetch("/api/plugins/nix-llama-bias/bias", {
    body: JSON.stringify({ endpoint, entries, model }),
    headers: getRequestHeaders(),
    method: "POST",
    redirect: "error",
  });

  if (!reply.ok) {
    throw new Error(`llama.cpp logit bias returned HTTP ${reply.status}`);
  }

  const bias: unknown = await reply.json();

  if (!bias || typeof bias !== "object" || Array.isArray(bias)) {
    throw new Error("Invalid llama.cpp logit bias response");
  }

  return bias as Record<string, unknown>;
};

const sillyTavern = (): SillyTavernGlobal => {
  const value = (globalThis as { SillyTavern?: SillyTavernGlobal }).SillyTavern;

  if (value === undefined) {
    throw new Error("SillyTavern global is missing");
  }

  return value;
};

export function init() {
  type PresetChange = {
    preset: {
      bias_preset_selected: unknown;
      bias_presets?: Record<string, BiasEntry[]>;
    };
    presetName: string;
    settings: ChatCompletionSettings;
  };
  type CompletionPayload = {
    chat_completion_source: string;
    custom_url: string;
    logit_bias?: unknown;
    model: string;
  };

  const { chatCompletionSettings, eventSource, eventTypes, getRequestHeaders } =
    sillyTavern().getContext();

  let cache: undefined | { bias: Record<string, unknown>; key: string };
  eventSource.on(
    eventTypes.OAI_PRESET_CHANGED_BEFORE,
    ({ preset, presetName, settings }: PresetChange) => {
      type SelectLike = {
        add: (option: unknown) => void;
        options: Iterable<{ value: string }>;
      };
      const name = preset.bias_preset_selected;
      const entries = preset.bias_presets?.[String(name)];

      if (
        typeof name !== "string" ||
        !presetName.startsWith("Nix - ") ||
        !Array.isArray(entries)
      ) {
        return;
      }

      // A user profile can be active at boot, so its bias map may not be seeded yet.
      if (!Object.hasOwn(settings.bias_presets, name)) {
        settings.bias_presets = {
          ...settings.bias_presets,
          [name]: entries.map((entry) => ({
            ...entry,
            id: entry.id || crypto.randomUUID(),
          })),
        };
      }

      const select = document.querySelector(
        "#openai_logit_bias_preset",
      ) as unknown as null | SelectLike;

      if (select === null) {
        throw new Error("missing #openai_logit_bias_preset");
      }

      if ([...select.options].every((option) => option.value !== name)) {
        select.add(new Option(name, name));
      }
    },
  );

  eventSource.on(
    eventTypes.CHAT_COMPLETION_SETTINGS_READY,
    async (payload: CompletionPayload) => {
      const {
        chat_completion_source: source,
        custom_url: url,
        model,
      } = payload;

      if (source !== "custom") {
        return;
      }

      const route = routes.find(
        ({ endpoint, model: alias }) =>
          alias === model && (url === endpoint || url === `${endpoint}/`),
      );

      if (!route) {
        return;
      }

      const { endpoint } = route;

      // Stock CUSTOM token IDs use the wrong vocabulary for these aliases.
      delete payload.logit_bias;
      const { bias_preset_selected, bias_presets } = chatCompletionSettings;
      const entries = bias_presets[bias_preset_selected];

      if (!Array.isArray(entries) || entries.length === 0) {
        return;
      }

      const key = JSON.stringify([endpoint, model, entries]);

      if (cache?.key !== key) {
        const [settled] = await Promise.allSettled([
          fetchBias(endpoint, entries, model, getRequestHeaders),
        ] as const);

        if (settled.status === "rejected") {
          console.error("SillyTavern Nix logit bias:", settled.reason);
          return;
        }

        cache = { bias: settled.value, key };
      }

      if (Object.keys(cache.bias).length > 0) {
        payload.logit_bias = cache.bias;
      }
    },
  );
}
