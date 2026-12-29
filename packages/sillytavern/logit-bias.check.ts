import assert from "node:assert/strict";
import { Buffer } from "node:buffer";
import { once } from "node:events";
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";
import path from "node:path";
import process from "node:process";
import { setTimeout } from "node:timers/promises";
import { pathToFileURL, URL } from "node:url";

import { usage } from "../ts-lib/cli.ts";
import { withCleanup } from "../ts-lib/outcome.ts";
import { readObjectFile } from "./json.ts";

type Route = { endpoint: string; model: string };

type TokenizerState = {
  calls: { content: unknown; model: unknown }[];
  fail: string | undefined;
  redirects: unknown[];
};

class TestOption {
  label: string;
  value: string;
  constructor(label: string, value: string) {
    this.label = label;
    this.value = value;
  }
}

const createEventSource = () => {
  const listeners = new Map<string, ((payload: unknown) => unknown)[]>();
  return {
    async emit(event: string, payload: unknown): Promise<void> {
      const eventListeners = listeners.get(event) ?? [];

      for (const listener of eventListeners) {
        await listener(payload);
      }
    },
    on(event: string, listener: (payload: unknown) => unknown): void {
      const current = listeners.get(event) ?? [];
      current.push(listener);
      listeners.set(event, current);
    },
  };
};

const createTokenizerServer = (routes: Route[], state: TokenizerState) =>
  createServer(async (request, response) => {
    if (request.url === "/redirected") {
      state.redirects.push(request.url);
      response.end("unexpected redirect");
      return;
    }

    assert.equal(request.method, "POST");
    assert.equal(request.url, "/tokenize");
    const chunks: Buffer[] = [];

    for await (const chunk of request) {
      chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk));
    }

    const parsed = JSON.parse(Buffer.concat(chunks).toString()) as {
      add_special: unknown;
      content: unknown;
      model: unknown;
      parse_special: unknown;
    };

    assert.equal(parsed.add_special, false);
    assert.equal(parsed.parse_special, false);

    const routeIndex = routes.findIndex(
      (route) => route.model === parsed.model,
    );

    assert.notEqual(routeIndex, -1);
    state.calls.push({ content: parsed.content, model: parsed.model });

    if (state.fail === "redirect") {
      response.writeHead(307, { Location: "/redirected" }).end();
      return;
    }

    if (state.fail === "status") {
      response.writeHead(503).end();
      return;
    }

    if (state.fail === "malformed") {
      response.end(JSON.stringify({ tokens: ["not a token"] }));
      return;
    }

    const offset = (routeIndex + 1) * 100;

    if (parsed.content === "slow") {
      await setTimeout(20);
    }

    response.end(
      JSON.stringify({
        tokens: parsed.content === "slow" ? [offset, offset + 1] : [offset + 1],
      }),
    );
  });

const listen = async (server: ReturnType<typeof createServer>) => {
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const address = server.address();
  assert.ok(address !== null && typeof address === "object");
  return `http://127.0.0.1:${address.port}`;
};

const createRouteFetch =
  (
    apiUrl: string,
    tokenizerUrl: string,
    routes: Route[],
    realFetch: typeof globalThis.fetch,
  ) =>
  (input: string | URL, init?: RequestInit) => {
    if (typeof input === "string" && input.startsWith("/")) {
      return realFetch(new URL(input, apiUrl), init);
    }

    const url = new URL(input);
    assert.ok(
      routes.some((route) => new URL(route.endpoint).origin === url.origin),
      `Unexpected upstream: ${url}`,
    );
    return realFetch(new URL(url.pathname, tokenizerUrl), init);
  };

const getRequestHeaders = () => ({ "Content-Type": "application/json" });

const main = async (): Promise<void> => {
  const [root, config, overlay] = process.argv.slice(2);

  if (root === undefined || config === undefined || overlay === undefined) {
    usage("usage: logit-bias.check.ts <st-root> <config.yaml> <overlay.json>");
    return;
  }

  const st = (file: string) =>
    import(pathToFileURL(path.join(root, file)).href);

  const extension = "public/scripts/extensions/third-party/nix-llama-bias";

  const manifest = JSON.parse(
    await readFile(path.join(root, extension, "manifest.json"), "utf8"),
  ) as { hooks: { activate: string }; js: string };

  const routesModule = (await st(`${extension}/routes.js`)) as {
    default: unknown;
  };

  assert.ok(Array.isArray(routesModule.default));
  const routes = routesModule.default as Route[];
  const [firstRoute, secondRoute, thirdRoute] = routes;
  assert.ok(firstRoute && secondRoute && thirdRoute);
  const overlayJson = readObjectFile(overlay, "overlay");

  const installedProfiles = (
    overlayJson["extension_settings"] as {
      connectionManager: { profiles: Record<string, unknown>[] };
    }
  ).connectionManager.profiles;

  assert.deepEqual(
    routes,
    installedProfiles
      .filter((profile) => !String(profile["id"]).endsWith(":pt-BR"))
      .map((profile) => ({
        endpoint: profile["api-url"],
        model: profile["model"],
      })),
  );
  assert.equal(
    installedProfiles.filter((profile) =>
      String(profile["id"]).endsWith(":pt-BR"),
    ).length,
    routes.length,
  );
  assert.deepEqual(
    routes,
    JSON.parse(process.env["YI_SILLYTAVERN_LLAMA_ROUTES"] ?? "null"),
  );

  const { setConfigFilePath } = (await st("src/util.js")) as {
    setConfigFilePath: (file: string) => void;
  };

  setConfigFilePath(config);

  const { loadPlugins } = (await st("src/plugin-loader.js")) as {
    loadPlugins: (
      app: unknown,
      directory: string,
    ) => Promise<() => Promise<void> | void>;
  };

  const { default: express } = (await st("node_modules/express/index.js")) as {
    default: (() => {
      use: (handler: unknown) => void;
    }) & { json: () => unknown };
  };

  const { event_types: eventTypes } = (await st(
    "public/scripts/events.js",
  )) as {
    event_types: Record<string, string>;
  };

  const app = express();
  app.use(express.json());
  const cleanupPlugins = await loadPlugins(app, path.join(root, "plugins"));

  const state: TokenizerState = {
    calls: [],
    fail: undefined,
    redirects: [],
  };

  const tokenizer = createTokenizerServer(routes, state);
  const api = createServer(app as never);
  const apiUrl = await listen(api);
  const tokenizerUrl = await listen(tokenizer);

  const routeTestFetch = createRouteFetch(
    apiUrl,
    tokenizerUrl,
    routes,
    globalThis.fetch,
  );

  const eventSource = createEventSource();

  const settings: {
    bias_preset_selected: string;
    bias_presets: Record<
      string,
      { id?: string; text: string; value: number }[]
    >;
  } = { bias_preset_selected: "Test", bias_presets: {} };

  const options: { value: string }[] = [];

  const select = {
    add(option: { value: string }) {
      options.push(option);
    },
    options,
  };

  Object.defineProperties(globalThis, {
    document: { value: { querySelector: () => select } },
    fetch: { value: routeTestFetch },
    localStorage: { value: { getItem: () => null } },
    Option: { value: TestOption },
    SillyTavern: {
      value: {
        getContext: () => ({
          chatCompletionSettings: settings,
          eventSource,
          eventTypes,
          getRequestHeaders,
        }),
      },
    },
  });

  const entries = [
    { text: "slow", value: -10 },
    { text: "fast", value: 1 },
    { text: "[77]", value: -80 },
  ];

  const generate = async (route: Route, source = "custom") => {
    const data = {
      chat_completion_source: source,
      custom_url: route.endpoint,
      logit_bias: { 999: -100 } as unknown,
      model: route.model,
    };

    await eventSource.emit(
      eventTypes["CHAT_COMPLETION_SETTINGS_READY"] ?? "",
      data,
    );
    return data.logit_bias;
  };

  await withCleanup(
    async () => {
      const client = (await st(`${extension}/${manifest.js}`)) as Record<
        string,
        () => Promise<void> | void
      >;

      await client[manifest.hooks.activate]?.();

      const presetEvent = {
        preset: {
          bias_preset_selected: "Test",
          bias_presets: { Test: entries },
        },
        settings,
      };

      await eventSource.emit(eventTypes["OAI_PRESET_CHANGED_BEFORE"] ?? "", {
        ...presetEvent,
        presetName: "User preset",
      });
      assert.deepEqual(settings.bias_presets, {});
      await eventSource.emit(eventTypes["OAI_PRESET_CHANGED_BEFORE"] ?? "", {
        ...presetEvent,
        presetName: "Nix - model",
      });
      assert.equal(select.options[0]?.value, "Test");
      assert.ok(settings.bias_presets["Test"]?.every((entry) => entry.id));
      const seeded = settings.bias_presets["Test"]?.[0];
      assert.ok(seeded);
      seeded.value = -11;
      await eventSource.emit(eventTypes["OAI_PRESET_CHANGED_BEFORE"] ?? "", {
        ...presetEvent,
        presetName: "Nix - model",
      });
      assert.equal(select.options.length, 1);
      assert.equal(settings.bias_presets["Test"]?.[0]?.value, -11);

      assert.deepEqual(await generate(firstRoute), {
        77: -80,
        100: -11,
        101: 1,
      });
      assert.equal(state.calls.length, 2);
      assert.deepEqual(await generate(firstRoute), {
        77: -80,
        100: -11,
        101: 1,
      });
      assert.equal(state.calls.length, 2);
      assert.deepEqual(await generate(secondRoute), {
        77: -80,
        200: -11,
        201: 1,
      });
      assert.deepEqual(await generate(thirdRoute), {
        77: -80,
        300: -11,
        301: 1,
      });

      settings.bias_presets["Test"] =
        settings.bias_presets["Test"]?.toReversed() ?? [];
      assert.deepEqual(await generate(thirdRoute), {
        77: -80,
        300: -11,
        301: -11,
      });
      assert.deepEqual(await generate(thirdRoute, "openai"), { 999: -100 });
      assert.deepEqual(
        await generate({
          ...firstRoute,
          endpoint: "https://example.invalid/v1",
        }),
        { 999: -100 },
      );

      const before = state.calls.length;

      const denied = await routeTestFetch("/api/plugins/nix-llama-bias/bias", {
        body: JSON.stringify({
          ...firstRoute,
          endpoint: "https://example.invalid/v1",
          entries,
        }),
        headers: getRequestHeaders(),
        method: "POST",
      });

      assert.equal(denied.status, 404);
      assert.equal(state.calls.length, before);

      settings.bias_presets["Test"] = [{ text: "retry", value: 3 }];

      for (const failure of ["redirect", "status", "malformed"]) {
        state.fail = failure;
        assert.equal(await generate(firstRoute), undefined);
      }

      assert.deepEqual(state.redirects, []);
      assert.equal(state.calls.length, before + 3);
      state.fail = undefined;
      assert.deepEqual(await generate(firstRoute), { 101: 3 });
      assert.equal(state.calls.length, before + 4);
    },
    async () => {
      api.closeAllConnections();
      tokenizer.closeAllConnections();
      api.close();
      tokenizer.close();
      await cleanupPlugins();
    },
  );
};

await main();
