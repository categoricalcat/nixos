import process from "node:process";

const routes = JSON.parse(process.env.YI_SILLYTAVERN_LLAMA_ROUTES ?? "[]");

export const info = {
  description:
    "Resolve SillyTavern logit bias against registered llama.cpp models.",
  id: "nix-llama-bias",
  name: "Nix llama.cpp logit bias",
};

export function init(router) {
  router.post("/bias", async (request, response) => {
    const { endpoint, entries, model } = request.body ?? {};
    const route = routes.find(
      (route) => route.endpoint === endpoint && route.model === model,
    );

    if (!route) {
      return response.sendStatus(404);
    }

    if (!Array.isArray(entries) || entries.length > 512) {
      return response.sendStatus(400);
    }

    try {
      return response.json(await tokenizeBias(route, entries));
    } catch (error) {
      console.error("SillyTavern Nix logit bias:", error.message);
      return response.sendStatus(502);
    }
  });
}

function explicitBiasTokens(text) {
  const trimmed = text.trim();

  if (trimmed.startsWith("[") && trimmed.endsWith("]")) {
    try {
      const ids = JSON.parse(trimmed);

      if (Array.isArray(ids) && ids.every((id) => typeof id === "number")) {
        return new Uint32Array(ids);
      }
    } catch {
      // A bracketed string that is not a token list is text.
    }
  }

  return null;
}

async function tokenizeBias({ endpoint, model }, entries) {
  const active = entries.filter((entry) => entry?.text);

  if (
    active.some(
      ({ text, value }) =>
        typeof text !== "string" ||
        text.length > 4096 ||
        !Number.isFinite(value) ||
        Math.abs(value) > 100,
    )
  ) {
    throw new Error("Invalid llama.cpp logit bias entries");
  }

  const url = new URL("/tokenize", endpoint);
  const controller = new AbortController();
  const signal = AbortSignal.any([
    controller.signal,
    AbortSignal.timeout(90_000),
  ]);
  const tokenizations = new Map();

  async function tokenize(text) {
    const reply = await fetch(url, {
      body: JSON.stringify({
        add_special: false,
        content: text,
        model,
        parse_special: false,
      }),
      headers: { "Content-Type": "application/json" },
      method: "POST",
      redirect: "error",
      signal,
    });

    if (!reply.ok) {
      throw new Error(`llama.cpp tokenizer returned HTTP ${reply.status}`);
    }

    const { tokens } = await reply.json();

    if (
      !Array.isArray(tokens) ||
      tokens.some((id) => !(Number.isSafeInteger(id) && id >= 0))
    ) {
      throw new Error("Invalid llama.cpp tokenizer response");
    }

    return tokens;
  }

  const result = {};

  try {
    for (let offset = 0; offset < active.length; offset += 4) {
      const batch = await Promise.all(
        active.slice(offset, offset + 4).map(async ({ text, value }) => {
          const explicit = explicitBiasTokens(text);

          if (explicit !== null) {
            return [explicit, value];
          }

          if (!tokenizations.has(text)) {
            tokenizations.set(text, tokenize(text));
          }

          return [await tokenizations.get(text), value];
        }),
      );

      // Apply in the UI's order even if tokenization finishes out of order.
      for (const [ids, value] of batch) {
        for (const id of ids) {
          result[id] = value;
        }
      }
    }

    return result;
  } finally {
    controller.abort();
  }
}
