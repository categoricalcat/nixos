import process from "node:process";

type BiasEntry = {
  text?: unknown;
  value?: unknown;
};

type PluginResponse = {
  json: (body: unknown) => unknown;
  sendStatus: (code: number) => unknown;
};

type PluginRouter = {
  post: (
    path: string,
    handler: (request: { body?: unknown }, response: PluginResponse) => unknown,
  ) => void;
};

type Result<T> = { error: unknown; ok: false } | { ok: true; value: T };

type Route = { endpoint: string; model: string };

const routes = JSON.parse(
  process.env["YI_SILLYTAVERN_LLAMA_ROUTES"] ?? "[]",
) as Route[];

export const info = {
  description:
    "Resolve SillyTavern logit bias against registered llama.cpp models.",
  id: "nix-llama-bias",
  name: "Nix llama.cpp logit bias",
};

export function init(router: PluginRouter) {
  router.post("/bias", async (request, response) => {
    const body = request.body;

    const endpoint =
      body !== null && typeof body === "object" && "endpoint" in body
        ? (body as { endpoint?: unknown }).endpoint
        : undefined;

    const entries =
      body !== null && typeof body === "object" && "entries" in body
        ? (body as { entries?: unknown }).entries
        : undefined;

    const model =
      body !== null && typeof body === "object" && "model" in body
        ? (body as { model?: unknown }).model
        : undefined;

    const route = routes.find(
      (candidate) =>
        candidate.endpoint === endpoint && candidate.model === model,
    );

    if (!route) {
      return response.sendStatus(404);
    }

    if (!Array.isArray(entries) || entries.length > 512) {
      return response.sendStatus(400);
    }

    const [settled] = await Promise.allSettled([
      tokenizeBias(route, entries as BiasEntry[]),
    ] as const);

    if (settled.status === "fulfilled") {
      return response.json(settled.value);
    }

    console.error(
      "SillyTavern Nix logit bias:",
      settled.reason instanceof Error
        ? settled.reason.message
        : String(settled.reason),
    );
    return response.sendStatus(502);
  });
}

function explicitBiasTokens(text: string) {
  const trimmed = text.trim();

  if (trimmed.startsWith("[") && trimmed.endsWith("]")) {
    // A bracketed string that is not a JSON token list falls through as text.
    const parsed = fromThrowable(() => JSON.parse(trimmed) as unknown);

    if (
      parsed.ok &&
      Array.isArray(parsed.value) &&
      parsed.value.every((id) => typeof id === "number")
    ) {
      return new Uint32Array(parsed.value);
    }
  }

  return null;
}

function fromThrowable<T>(run: () => T): Result<T> {
  // eslint-disable-next-line no-restricted-syntax -- synchronous JS FFI boundary in standalone plugin
  try {
    return { ok: true, value: run() };
  } catch (error) {
    return { error, ok: false };
  }
}

async function tokenizeBias(route: Route, entries: BiasEntry[]) {
  const active = entries.filter((entry) => entry.text);

  if (
    active.some(
      ({ text, value }) =>
        typeof text !== "string" ||
        text.length > 4096 ||
        typeof value !== "number" ||
        !Number.isFinite(value) ||
        Math.abs(value) > 100,
    )
  ) {
    throw new Error("Invalid llama.cpp logit bias entries");
  }

  const url = new URL("/tokenize", route.endpoint);
  const controller = new AbortController();

  const signal = AbortSignal.any([
    controller.signal,
    AbortSignal.timeout(90_000),
  ]);

  const tokenizations = new Map<string, Promise<number[]>>();

  async function tokenize(text: string) {
    const reply = await fetch(url, {
      body: JSON.stringify({
        add_special: false,
        content: text,
        model: route.model,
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

    const parsed: unknown = await reply.json();

    const tokens =
      parsed !== null && typeof parsed === "object" && "tokens" in parsed
        ? (parsed as { tokens: unknown }).tokens
        : undefined;

    if (
      !Array.isArray(tokens) ||
      tokens.some((id) => !(Number.isSafeInteger(id) && (id as number) >= 0))
    ) {
      throw new Error("Invalid llama.cpp tokenizer response");
    }

    return tokens as number[];
  }

  const result: Record<string, unknown> = {};

  const runBatches = async () => {
    for (let offset = 0; offset < active.length; offset += 4) {
      const batch = await Promise.all(
        active.slice(offset, offset + 4).map(async ({ text, value }) => {
          const content = text as string;
          const explicit = explicitBiasTokens(content);

          if (explicit !== null) {
            return [explicit, value] as const;
          }

          if (!tokenizations.has(content)) {
            tokenizations.set(content, tokenize(content));
          }

          return [await tokenizations.get(content), value] as const;
        }),
      );

      // Apply in the UI's order even if tokenization finishes out of order.
      for (const [ids, value] of batch) {
        if (ids === undefined) {
          throw new Error("Invalid llama.cpp tokenizer response");
        }

        for (const id of ids) {
          result[String(id)] = value;
        }
      }
    }

    return result;
  };

  const [settled] = await Promise.allSettled([runBatches()] as const);
  controller.abort();
  if (settled.status === "rejected") throw settled.reason;
  return settled.value;
}
