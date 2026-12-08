import assert from "node:assert/strict";
import { Buffer } from "node:buffer";
import { once } from "node:events";
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";
import path from "node:path";
import process from "node:process";
import { setTimeout } from "node:timers/promises";
import { pathToFileURL, URL } from "node:url";

const [root, config, overlay] = process.argv.slice(2);
const st = (file) => import(pathToFileURL(path.join(root, file)).href);
const extension = "public/scripts/extensions/third-party/nix-llama-bias";
const manifest = JSON.parse(
  await readFile(path.join(root, extension, "manifest.json"), "utf8"),
);
const { default: routes } = await st(`${extension}/routes.js`);
const installedProfiles = JSON.parse(await readFile(overlay, "utf8"))
  .extension_settings.connectionManager.profiles;
assert.deepEqual(
  routes,
  installedProfiles.map((profile) => ({
    endpoint: profile["api-url"],
    model: profile.model,
  })),
);
assert.deepEqual(routes, JSON.parse(process.env.YI_SILLYTAVERN_LLAMA_ROUTES));

const { setConfigFilePath } = await st("src/util.js");
setConfigFilePath(config);
const { loadPlugins } = await st("src/plugin-loader.js");
const { default: express } = await st("node_modules/express/index.js");
const { EventEmitter } = await st("public/lib/eventemitter.js");
const { event_types: eventTypes } = await st("public/scripts/events.js");
const app = express();
app.use(express.json());
const cleanupPlugins = await loadPlugins(app, path.join(root, "plugins"));

const calls = [];
const redirects = [];
let fail;
const tokenizer = createServer(async (request, response) => {
  if (request.url === "/redirected") {
    redirects.push(request.url);
    return response.end("unexpected redirect");
  }

  assert.equal(request.method, "POST");
  assert.equal(request.url, "/tokenize");
  const body = await Array.fromAsync(request);
  const { add_special, content, model, parse_special } = JSON.parse(
    Buffer.concat(body),
  );
  assert.equal(add_special, false);
  assert.equal(parse_special, false);
  const routeIndex = routes.findIndex((route) => route.model === model);
  assert.notEqual(routeIndex, -1);
  calls.push({ content, model });

  if (fail === "redirect") {
    return response.writeHead(307, { Location: "/redirected" }).end();
  }

  if (fail === "status") {
    return response.writeHead(503).end();
  }

  if (fail === "malformed") {
    return response.end(JSON.stringify({ tokens: ["not a token"] }));
  }

  const offset = (routeIndex + 1) * 100;

  if (content === "slow") {
    await setTimeout(20);
  }

  return response.end(
    JSON.stringify({
      tokens: content === "slow" ? [offset, offset + 1] : [offset + 1],
    }),
  );
});

async function listen(server) {
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  return `http://127.0.0.1:${server.address().port}`;
}

const api = createServer(app);
const apiUrl = await listen(api);
const tokenizerUrl = await listen(tokenizer);
const realFetch = globalThis.fetch;

function routeTestFetch(input, init) {
  if (typeof input === "string" && input.startsWith("/")) {
    return realFetch(new URL(input, apiUrl), init);
  }

  const url = new URL(input);
  assert.ok(
    routes.some((route) => new URL(route.endpoint).origin === url.origin),
    `Unexpected upstream: ${url}`,
  );
  return realFetch(new URL(url.pathname, tokenizerUrl), init);
}

// Exercise the actual SillyTavern emitter and its awaited listeners.
// eslint-disable-next-line unicorn/prefer-event-target
const eventSource = new EventEmitter();
const getRequestHeaders = () => ({ "Content-Type": "application/json" });
const settings = { bias_preset_selected: "Test", bias_presets: {} };
const options = [];
const select = {
  add(option) {
    options.push(option);
  },
  options,
};
class TestOption {
  constructor(label, value) {
    this.label = label;
    this.value = value;
  }
}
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

async function generate(route, source = "custom") {
  const data = {
    chat_completion_source: source,
    custom_url: route.endpoint,
    logit_bias: { 999: -100 },
    model: route.model,
  };
  await eventSource.emit(eventTypes.CHAT_COMPLETION_SETTINGS_READY, data);
  return data.logit_bias;
}

try {
  const client = await st(`${extension}/${manifest.js}`);
  await client[manifest.hooks.activate]();

  const presetEvent = {
    preset: { bias_preset_selected: "Test", bias_presets: { Test: entries } },
    settings,
  };
  await eventSource.emit(eventTypes.OAI_PRESET_CHANGED_BEFORE, {
    ...presetEvent,
    presetName: "User preset",
  });
  assert.deepEqual(settings.bias_presets, {});
  await eventSource.emit(eventTypes.OAI_PRESET_CHANGED_BEFORE, {
    ...presetEvent,
    presetName: "Nix - model",
  });
  assert.equal(select.options[0].value, "Test");
  assert.ok(settings.bias_presets.Test.every((entry) => entry.id));
  settings.bias_presets.Test[0].value = -11;
  await eventSource.emit(eventTypes.OAI_PRESET_CHANGED_BEFORE, {
    ...presetEvent,
    presetName: "Nix - model",
  });
  assert.equal(select.options.length, 1);
  assert.equal(settings.bias_presets.Test[0].value, -11);

  assert.deepEqual(await generate(routes[0]), { 77: -80, 100: -11, 101: 1 });
  assert.equal(calls.length, 2);
  assert.deepEqual(await generate(routes[0]), { 77: -80, 100: -11, 101: 1 });
  assert.equal(calls.length, 2);
  assert.deepEqual(await generate(routes[1]), { 77: -80, 200: -11, 201: 1 });
  assert.deepEqual(await generate(routes[2]), { 77: -80, 300: -11, 301: 1 });

  settings.bias_presets.Test.reverse();
  assert.deepEqual(await generate(routes[2]), { 77: -80, 300: -11, 301: -11 });
  assert.deepEqual(await generate(routes[2], "openai"), { 999: -100 });
  assert.deepEqual(
    await generate({ ...routes[0], endpoint: "https://example.invalid/v1" }),
    { 999: -100 },
  );

  const before = calls.length;
  const denied = await routeTestFetch("/api/plugins/nix-llama-bias/bias", {
    body: JSON.stringify({
      ...routes[0],
      endpoint: "https://example.invalid/v1",
      entries,
    }),
    headers: getRequestHeaders(),
    method: "POST",
  });
  assert.equal(denied.status, 404);
  assert.equal(calls.length, before);

  settings.bias_presets.Test = [{ text: "retry", value: 3 }];

  for (fail of ["redirect", "status", "malformed"]) {
    assert.equal(await generate(routes[0]), undefined);
  }

  assert.deepEqual(redirects, []);
  assert.equal(calls.length, before + 3);
  fail = undefined;
  assert.deepEqual(await generate(routes[0]), { 101: 3 });
  assert.equal(calls.length, before + 4);
} finally {
  api.closeAllConnections();
  tokenizer.closeAllConnections();
  api.close();
  tokenizer.close();
  await cleanupPlugins();
}
