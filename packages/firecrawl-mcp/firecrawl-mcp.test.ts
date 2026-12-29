import assert from "node:assert/strict";
import { mock, test } from "node:test";

import { isRecord } from "../ts-lib/guards.ts";
import { withCleanup } from "../ts-lib/outcome.ts";
import {
  callTool,
  expectToolError,
  fixtureCategories,
  fixtureConfig,
  handleLine,
  jsonResponse,
  listTools,
  mockState,
  request,
  searxBody,
  SEARXNG,
} from "./test-support.ts";

const schemaProperties = (schema: unknown) => {
  assert.ok(isRecord(schema));
  const properties = schema["properties"];
  assert.ok(isRecord(properties));
  return properties;
};

const searchCategoryItems = (
  tools: { inputSchema: unknown; name: string }[],
) => {
  const categories = schemaProperties(
    tools.find((tool) => tool.name === "search")?.inputSchema,
  )["categories"];

  assert.ok(isRecord(categories));
  const items = categories["items"];
  assert.ok(isRecord(items));
  return items;
};

// --- example: tools/list ----------------------------------------------------

// These two run first and in this order: once primed, /config stays cached
// for LISTING_TTL_MS so every later test in this file shares the fixture.
test("tools/list leaves category items unconstrained when /config is unavailable", async () => {
  mockState.handler = (url) => {
    assert.equal(url, `${SEARXNG}/config`);
    return jsonResponse("{}", 500);
  };

  const tools = await listTools();
  assert.deepEqual(
    tools.map((tool) => tool.name).toSorted((a, b) => a.localeCompare(b)),
    ["job", "map", "scrape", "search"],
  );
  assert.equal(searchCategoryItems(tools)["enum"], undefined);
});

test("tools/call rejects unlisted search arguments without fetching /config", async () => {
  mockState.handler = () => {
    throw new Error("unexpected fetch");
  };

  await expectToolError(
    "search",
    { query: "q", timeRange: "day" },
    /unknown arguments: timeRange/,
  );
});

test("tools/list fills the categories enum from /config, retrying cold connect errors", async () => {
  let attempts = 0;

  mockState.handler = (url) => {
    assert.equal(url, `${SEARXNG}/config`);
    attempts += 1;
    if (attempts < 3) throw new TypeError("fetch failed");
    return jsonResponse(fixtureConfig);
  };

  assert.deepEqual(
    searchCategoryItems(await listTools())["enum"],
    fixtureCategories,
  );
  assert.equal(attempts, 3);
});

// --- example: schemas ---------------------------------------------------------

const FORBIDDEN_COMBINATORS = new Set([
  "$ref",
  "allOf",
  "anyOf",
  "not",
  "oneOf",
]);

const SCALAR_TYPES = new Set([
  "boolean",
  "integer",
  "null",
  "number",
  "string",
]);

const nestedSchemaIssues = (value: unknown, path: string): string[] => {
  if (isRecord(value)) return flatSchemaIssues(value, path);

  if (!Array.isArray(value)) return [];

  const issues: string[] = [];

  for (const [index, entry] of value.entries()) {
    if (isRecord(entry)) {
      issues.push(...flatSchemaIssues(entry, `${path}[${index}]`));
    }
  }

  return issues;
};

const propertyIssues = (
  properties: Record<string, unknown>,
  path: string,
): string[] => {
  const issues: string[] = [];

  for (const [name, property] of Object.entries(properties)) {
    if (!isRecord(property)) {
      issues.push(`${path}.${name}: property not an object`);
      continue;
    }

    const type = property["type"];

    if (type === "array") {
      const items = property["items"];

      if (!isRecord(items) || !SCALAR_TYPES.has(String(items["type"]))) {
        issues.push(`${path}.${name}: array items not scalar`);
      }
    } else if (!SCALAR_TYPES.has(String(type))) {
      issues.push(`${path}.${name}: not a scalar or scalar-array`);
    }
  }

  return issues;
};

const flatSchemaIssues = (schema: unknown, path: string): string[] => {
  if (!isRecord(schema)) return [`${path}: not an object`];

  const issues: string[] = [];

  for (const [key, value] of Object.entries(schema)) {
    if (FORBIDDEN_COMBINATORS.has(key)) {
      issues.push(`${path}: ${key} combinator`);
    }

    issues.push(...nestedSchemaIssues(value, `${path}.${key}`));
  }

  const properties = schema["properties"];

  if (isRecord(properties)) issues.push(...propertyIssues(properties, path));

  return issues;
};

test("shipped schemas are flat: every property is a scalar or an array of scalars", async () => {
  const tools = await listTools();

  const issues = tools.flatMap((tool) =>
    flatSchemaIssues(tool.inputSchema, tool.name),
  );

  assert.deepEqual(issues, [], `flat-schema violations:\n${issues.join("\n")}`);
});

test("every integer-typed schema property is rejected at runtime when fractional", async () => {
  mockState.handler = () => {
    throw new Error("unexpected fetch");
  };

  const required: Record<string, Record<string, unknown>> = {
    map: { url: "https://example.com" },
    scrape: { url: "https://example.com" },
    search: { query: "q" },
  };

  const integral: string[] = [];
  const tools = await listTools();

  for (const tool of tools) {
    const properties = Object.entries(schemaProperties(tool.inputSchema));

    for (const [name, property] of properties) {
      if (!isRecord(property) || property["type"] !== "integer") continue;
      integral.push(`${tool.name}.${name}`);
      await expectToolError(
        tool.name,
        { ...required[tool.name], [name]: 1.5 },
        new RegExp(name),
      );
    }
  }

  assert.deepEqual(
    integral.toSorted((a, b) => a.localeCompare(b)),
    [
      "map.limit",
      "map.maxAge",
      "scrape.maxAge",
      "scrape.timeout",
      "scrape.waitFor",
      "search.maxAge",
      "search.pageno",
    ],
  );
});

// --- example: RPC dispatch ------------------------------------------------------

test("initialize echoes the requested protocolVersion", async () => {
  const response = await request("initialize", {
    protocolVersion: "2025-06-18",
  });

  assert.ok("result" in response, JSON.stringify(response));
  const result = response.result as { protocolVersion: string };
  assert.equal(result.protocolVersion, "2025-06-18");
});

test("Object.prototype names are neither tools nor methods", async () => {
  for (const name of ["constructor", "toString", "__proto__"]) {
    await expectToolError(name, {}, /unknown tool/);
    const response = await request(name, undefined);
    assert.ok(
      "error" in response && response.error.code === -32_601,
      `${name}: ${JSON.stringify(response)}`,
    );
  }
});

test("arguments the schema does not list are rejected, naming them", async () => {
  mockState.handler = () => {
    throw new Error("unexpected fetch");
  };

  const cases: [string, string, string][] = [
    ["search", '{"query":"q","timeRange":"day"}', "timeRange"],
    ["search", '{"query":"q","format":"html"}', "format"],
    ["scrape", '{"url":"https://example.com","__proto__":1}', "__proto__"],
    ["map", '{"url":"https://example.com","constructor":5}', "constructor"],
  ];

  for (const [name, json, unknownKey] of cases) {
    await expectToolError(
      name,
      JSON.parse(json),
      new RegExp(`unknown arguments: ${unknownKey}`),
    );
  }
});

test("tools/call rejects non-object arguments", async () => {
  mockState.handler = () => {
    throw new Error("unexpected fetch");
  };

  for (const bad of ["foo", 123, null, [], ["a"]]) {
    await expectToolError("search", bad, /arguments must be an object/);
  }
});

test("stdio framing ignores null, non-objects, notifications, and bad ids without crashing", async () => {
  for (const line of [
    "",
    " \t",
    "{not json",
    "null",
    "[]",
    "42",
    '"x"',
    '{"method":"notifications/initialized"}',
    '{"id":null,"method":"ping"}',
    '{"id":true,"method":"ping"}',
    '{"id":{},"method":"ping"}',
  ]) {
    assert.equal(await handleLine(line), null, line);
  }

  const ping = await handleLine('{"id":1,"method":"ping"}');
  assert.deepEqual(JSON.parse(ping ?? ""), {
    id: 1,
    jsonrpc: "2.0",
    result: {},
  });

  const nonStringMethod = await handleLine('{"id":2,"method":["ping"]}');

  const parsed = JSON.parse(nonStringMethod ?? "") as {
    error?: { code: number };
    id: number;
  };

  assert.equal(parsed.id, 2);
  assert.equal(parsed.error?.code, -32_601);
});

test("tools/list refreshes /config after TTL and keeps last-good listing on refresh failure", async () => {
  // Capture real clock before enabling the mock (which otherwise starts at 0).
  const expired = Date.now() + 60_001;
  mock.timers.enable({ apis: ["Date"], now: expired });

  await withCleanup(
    async () => {
      // Refresh failure must attempt /config and keep the last-good fixture enum.
      mockState.fetchCount = 0;

      mockState.handler = (url) => {
        assert.equal(url, `${SEARXNG}/config`);
        return jsonResponse("{}", 503);
      };

      assert.deepEqual(
        searchCategoryItems(await listTools())["enum"],
        fixtureCategories,
      );
      assert.equal(mockState.fetchCount, 1);

      // Next call retries immediately and adopts the updated listing (adding "zh").
      const updatedCategories = [...fixtureCategories, "zh"];

      const updatedConfig = JSON.stringify({
        ...JSON.parse(fixtureConfig),
        categories: updatedCategories,
      });

      mockState.fetchCount = 0;

      mockState.handler = (url) => {
        if (url === `${SEARXNG}/config`) return jsonResponse(updatedConfig);
        assert.ok(url.startsWith(`${SEARXNG}/search?`), url);
        return jsonResponse(searxBody({}));
      };

      assert.deepEqual(
        searchCategoryItems(await listTools())["enum"],
        updatedCategories,
      );
      assert.equal(mockState.fetchCount, 1);

      // Within TTL, search reuses the refreshed listing with 0 extra /config fetches.
      mockState.fetchCount = 0;

      const result = await callTool("search", {
        categories: ["zh"],
        query: "nixos",
      });

      assert.equal(result.isError, undefined);
      assert.equal(mockState.fetchCount, 1);
    },
    () => {
      mock.timers.reset();
    },
  );
});

test("FIRECRAWL_DISABLE_ASYNC hides async and job from tools/list and rejects them on tools/call", async () => {
  const original = process.env["FIRECRAWL_DISABLE_ASYNC"];

  await withCleanup(
    async () => {
      process.env["FIRECRAWL_DISABLE_ASYNC"] = "1";
      const tools = await listTools();
      assert.deepEqual(
        tools.map((tool) => tool.name),
        ["map", "scrape", "search"],
      );

      for (const tool of tools) {
        assert.equal(
          Object.hasOwn(schemaProperties(tool.inputSchema), "async"),
          false,
        );
      }

      await expectToolError(
        "job",
        { action: "status", jobId: "00000000-0000-0000-0000-000000000000" },
        /async_requires_isolated_session/,
      );
      await expectToolError(
        "scrape",
        { async: true, url: "https://example.org" },
        /async_requires_isolated_session/,
      );
    },
    () => {
      if (original === undefined) delete process.env["FIRECRAWL_DISABLE_ASYNC"];
      else process.env["FIRECRAWL_DISABLE_ASYNC"] = original;
    },
  );
});
