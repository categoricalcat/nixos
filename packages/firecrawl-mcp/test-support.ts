// Shared node:test support for the firecrawl-mcp suite: endpoint setup, the
// mocked fetch transport, RPC helpers, the fixture instance listing, and
// seeded PRNG helpers.
//
// Evidence label: the package is type-checked (tsc --noEmit at build),
// example-tested and seeded-property-tested by the *.test.ts files (node
// --test at check). This is NOT formal verification, and the structural
// flat-schema test is NOT an actual llama.cpp grammar compile — only the
// live OpenCode/llama.cpp registration smoke test may claim grammar-compiler
// compatibility.

import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import dns from "node:dns/promises";
import { after, afterEach, before, mock } from "node:test";

import type { EngineInfo } from "./searxng-contract.ts";

export const FIRECRAWL = "http://firecrawl.test";
export const SEARXNG = "http://searxng.test";

// The tool modules read their endpoints at import time, so the mocked
// origins are set before the server's dynamic import. Test files reach the
// server only through this module and never import a tool module
// statically.
process.env["FIRECRAWL_API_URL"] = FIRECRAWL;
process.env["SEARXNG_URL"] = SEARXNG;
const testRoot = process.env["TMPDIR"];

if (
  !testRoot ||
  process.env["FIRECRAWL_QUEUE_SOCKET"] !== `${testRoot}/mcp-test-socket`
) {
  throw new Error(
    "Use the disposable PostgreSQL cluster from the package check",
  );
}

process.env["FIRECRAWL_CACHE_SCOPE"] = randomUUID();
const { handleLine, respond } = await import("./firecrawl-mcp.ts");
const { cacheClear } = await import("./cache.ts");
export { handleLine };

// --- mock HTTP ------------------------------------------------------------

type MockHandler = (
  url: string,
  init?: RequestInit,
) => Promise<Response> | Response;

// The mock transport is installed over the global for the whole file via
// Object.defineProperty (configurable, writable): plain `globalThis.fetch =
// …` assignment is what the lint rules reserve for production code, and the
// defineProperty form restores the real transport just as cleanly.
export const mockState: {
  fetchCount: number;
  handler: MockHandler;
} = {
  fetchCount: 0,
  handler: () => {
    throw new Error("unexpected fetch");
  },
};

const realFetch = globalThis.fetch;

const mockFetch: typeof fetch = async (input, init) => {
  mockState.fetchCount += 1;
  return await mockState.handler(String(input), init);
};

const installFetch = (transport: typeof fetch) =>
  Object.defineProperty(globalThis, "fetch", {
    configurable: true,
    value: transport,
    writable: true,
  });

// The resolver is mocked like the transport, so the Nix sandbox (no
// network) stays deterministic; by default every host resolves.
export const resolvesEveryHost = () =>
  Promise.resolve({ address: "192.0.2.1", family: 4 });

export const dnsState: {
  lookup: (host: string) => Promise<unknown>;
  lookups: string[];
} = {
  lookup: resolvesEveryHost,
  lookups: [],
};

before(() => {
  installFetch(mockFetch);
  mock.method(dns, "lookup", (host: string) => {
    dnsState.lookups.push(host);
    return dnsState.lookup(host);
  });
});
after(() => {
  installFetch(realFetch);
  mock.restoreAll();
});
afterEach(async () => {
  await cacheClear();
});

export const dnsError = (code: string) =>
  Object.assign(new Error(`getaddrinfo ${code}`), { code });

export const jsonResponse = (body: string, status = 200) =>
  new Response(body, { status });

export const searxBody = (overrides: Record<string, unknown>) =>
  JSON.stringify({
    answers: [],
    corrections: [],
    infoboxes: [],
    query: "q",
    results: [],
    suggestions: [],
    unresponsive_engines: [],
    ...overrides,
  });

// --- fixture instance listing ---------------------------------------------

export const fixtureCategories = [
  "books",
  "general",
  "it",
  "news",
  "packages",
  "q&a",
  "repos",
  "science",
];

// Covers every paging/time_range combination, a disabled engine, a non-tab
// category with only disabled engines (books), and categories (it, repos)
// whose only engine lacks both, as on the live instance.
export const fixtureEngineTable: Record<string, EngineInfo> = {
  arxiv: {
    categories: ["science"],
    enabled: true,
    paging: true,
    shortcut: "ar",
    timeRange: false,
  },
  brave: {
    categories: ["general"],
    enabled: true,
    paging: true,
    shortcut: "br",
    timeRange: true,
  },
  "brave.news": {
    categories: ["news"],
    enabled: true,
    paging: true,
    shortcut: "bn",
    timeRange: true,
  },
  duckduckgo: {
    categories: ["general"],
    enabled: true,
    paging: true,
    shortcut: "ddg",
    timeRange: true,
  },
  "duckduckgo news": {
    categories: ["news"],
    enabled: true,
    paging: true,
    shortcut: "ddgn",
    timeRange: true,
  },
  github: {
    categories: ["it", "repos"],
    enabled: true,
    paging: false,
    shortcut: "gh",
    timeRange: false,
  },
  "google scholar": {
    categories: ["science"],
    enabled: false,
    paging: true,
    shortcut: "gs",
    timeRange: true,
  },
  openlibrary: {
    categories: ["general", "books"],
    enabled: false,
    paging: true,
    shortcut: "ol",
    timeRange: false,
  },
  wikinews: {
    categories: ["news"],
    enabled: true,
    paging: false,
    shortcut: "wn",
    timeRange: true,
  },
  wikipedia: {
    categories: ["general"],
    enabled: true,
    paging: false,
    shortcut: "wp",
    timeRange: false,
  },
};

export const fixtureEngines = Object.keys(fixtureEngineTable);

export const fixtureConfig = JSON.stringify({
  categories: fixtureCategories,
  engines: Object.entries(fixtureEngineTable).map(([name, engine]) => ({
    categories: engine.categories,
    enabled: engine.enabled,
    name,
    paging: engine.paging,
    shortcut: engine.shortcut,
    time_range_support: engine.timeRange,
  })),
});

// --- RPC helpers ------------------------------------------------------------

interface RpcResult {
  content: { text: string; type: string }[];
  isError?: boolean;
}

interface ShippedTool {
  description: string;
  inputSchema: unknown;
  name: string;
}

export const request = (method: string, parameters: unknown) =>
  respond({ id: 1, method, params: parameters }, 1);

export const listTools = async (): Promise<ShippedTool[]> => {
  const response = await request("tools/list", undefined);
  assert.ok("result" in response, JSON.stringify(response));
  return (response.result as { tools: ShippedTool[] }).tools;
};

export const callTool = async (name: string, toolArguments: unknown) => {
  const response = await request("tools/call", {
    arguments: toolArguments,
    name,
  });

  assert.ok("result" in response, JSON.stringify(response));
  return response.result as RpcResult;
};

export const toolText = (result: RpcResult) => result.content[0]?.text ?? "";

export const expectToolError = async (
  name: string,
  toolArguments: unknown,
  match: RegExp,
) => {
  const result = await callTool(name, toolArguments);
  assert.equal(result.isError, true, JSON.stringify(result));
  assert.match(toolText(result), match, JSON.stringify(result));
};

// Each case overrides a valid base call ({ url: "https://example.com" }).
export const expectToolErrors = async (
  name: string,
  cases: [Record<string, unknown>, RegExp][],
) => {
  for (const [overrides, match] of cases) {
    await expectToolError(
      name,
      { url: "https://example.com", ...overrides },
      match,
    );
  }
};

// --- seeded PRNG ------------------------------------------------------------

// mulberry32-style dependency-free PRNG. The accumulator keeps growing
// between calls (Math.trunc, no int32 wrap), but every mixing step coerces
// bitwise, so the sequence stays fully deterministic.
export const mulberry32 = (seed: number) => {
  let state = seed;

  return () => {
    state = Math.trunc(state + 0x6d_2b_79_f5);
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4_294_967_296;
  };
};

// Random pick-without-replacement, i.e. a uniform permutation.
export const shuffle = <T>(items: readonly T[], random: () => number): T[] => {
  const remaining = [...items];
  const picked: T[] = [];

  while (remaining.length > 0) {
    const [item] = remaining.splice(Math.floor(random() * remaining.length), 1);
    if (item !== undefined) picked.push(item);
  }

  return picked;
};
