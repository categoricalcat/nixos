import routes from "./routes.js";

export function init() {
  const { chatCompletionSettings, eventSource, eventTypes, getRequestHeaders } =
    globalThis.SillyTavern.getContext();
  let cache;
  eventSource.on(
    eventTypes.OAI_PRESET_CHANGED_BEFORE,
    ({ preset, presetName, settings }) => {
      const name = preset.bias_preset_selected;
      const entries = preset.bias_presets?.[name];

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

      const select = document.querySelector("#openai_logit_bias_preset");

      if ([...select.options].every((option) => option.value !== name)) {
        select.add(new Option(name, name));
      }
    },
  );

  eventSource.on(eventTypes.CHAT_COMPLETION_SETTINGS_READY, async (payload) => {
    const { chat_completion_source: source, custom_url: url, model } = payload;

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

    try {
      if (cache?.key !== key) {
        const reply = await fetch("/api/plugins/nix-llama-bias/bias", {
          body: JSON.stringify({ endpoint, entries, model }),
          headers: getRequestHeaders(),
          method: "POST",
          redirect: "error",
        });

        if (!reply.ok) {
          throw new Error(`llama.cpp logit bias returned HTTP ${reply.status}`);
        }

        const bias = await reply.json();

        if (!bias || typeof bias !== "object" || Array.isArray(bias)) {
          throw new Error("Invalid llama.cpp logit bias response");
        }

        cache = { bias, key };
      }

      if (Object.keys(cache.bias).length > 0) {
        payload.logit_bias = cache.bias;
      }
    } catch (error) {
      console.error("SillyTavern Nix logit bias:", error);
    }
  });
}
