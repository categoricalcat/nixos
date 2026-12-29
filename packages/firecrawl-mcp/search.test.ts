import assert from "node:assert/strict";
import { before, mock, test } from "node:test";

import { withCleanup } from "../ts-lib/outcome.ts";
import { transaction } from "./postgres.ts";
import {
  callTool,
  expectToolError,
  fixtureConfig,
  jsonResponse,
  listTools,
  mockState,
  searxBody,
  SEARXNG,
  toolText,
} from "./test-support.ts";

const { LISTING_TTL_MS, spreadEngineResults } = await import("./search.ts");

// Once primed, the /config listing stays cached for LISTING_TTL_MS so every
// name check below runs against that fixture without extra /config fetches.
before(async () => {
  mockState.handler = (url) => {
    assert.equal(url, `${SEARXNG}/config`);
    return jsonResponse(fixtureConfig);
  };

  await listTools();
});

const resetFetchCount = () => {
  mockState.fetchCount = 0;
};

test("search returns plugin-only answers verbatim without a retry (answers count as payload)", async () => {
  const body = searxBody({
    answers: [
      {
        answer: "e0a09bf9c0d3af5a",
        name: "Hash plugin",
        url: "https://md5.example",
      },
    ],
    unresponsive_engines: [["brave", "timeout"]],
  });

  mockState.handler = (url) => {
    assert.ok(url.startsWith(`${SEARXNG}/search?`), url);
    return jsonResponse(body);
  };

  resetFetchCount();
  const result = await callTool("search", { query: "md5 hello" });
  assert.equal(mockState.fetchCount, 1);
  assert.equal(toolText(result), body);
});

test("search returns valid zero results verbatim without a retry", async () => {
  const body = searxBody({});
  mockState.handler = () => jsonResponse(body);
  resetFetchCount();
  const result = await callTool("search", { query: "no results anywhere" });
  assert.equal(mockState.fetchCount, 1);
  assert.equal(toolText(result), body);
});

test("search retries once when every engine failed transiently", async () => {
  const failing = searxBody({
    unresponsive_engines: [
      ["brave", "timeout"],
      ["duckduckgo", "too many requests"],
    ],
  });

  const recovered = searxBody({ results: [{ title: "t", url: "https://x" }] });
  let calls = 0;

  mockState.handler = () => {
    calls += 1;
    return jsonResponse(calls === 1 ? failing : recovered);
  };

  const result = await callTool("search", { query: "q" });
  assert.equal(calls, 2);
  assert.equal(toolText(result), recovered);
});

test("search does not retry non-transient failures and returns the body as it is", async () => {
  const body = searxBody({
    unresponsive_engines: [["brave", "HTTP error 500"]],
  });

  mockState.handler = () => jsonResponse(body);
  resetFetchCount();
  const result = await callTool("search", { query: "q" });
  assert.equal(mockState.fetchCount, 1);
  assert.equal(toolText(result), body);
});

test("search returns partial unresponsive_engines with results as they are", async () => {
  const body = searxBody({
    results: [{ title: "t", url: "https://x" }],
    unresponsive_engines: [["brave", "timeout"]],
  });

  mockState.handler = () => jsonResponse(body);
  resetFetchCount();
  const result = await callTool("search", { query: "q" });
  assert.equal(mockState.fetchCount, 1);
  assert.equal(toolText(result), body);
});

const engineHit = (engine: string, n: number) => ({
  engine,
  title: `${engine} ${n}`,
  url: `https://x/${engine}/${n}`,
});

test("search caps each engine at 10 and round-robin interleaves, keeping everything else verbatim", async () => {
  const body = searxBody({
    answers: [{ answer: "a", name: "plugin", url: "https://x" }],
    results: [
      engineHit("brave", 1),
      engineHit("duckduckgo", 1),
      ...[2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12].map((n) => engineHit("brave", n)),
      engineHit("duckduckgo", 2),
      engineHit("bing", 1),
      { title: "no engine field", url: "https://x/free" },
    ],
    unresponsive_engines: [["brave", "timeout"]],
  });

  mockState.handler = () => jsonResponse(body);
  const result = await callTool("search", { query: "q" });

  const json = JSON.parse(toolText(result)) as {
    answers: unknown[];
    results: { title: string }[];
    unresponsive_engines: unknown;
  };

  assert.deepEqual(
    json.results.map((entry) => entry.title),
    [
      "brave 1",
      "duckduckgo 1",
      "bing 1",
      "no engine field",
      "brave 2",
      "duckduckgo 2",
      ...[3, 4, 5, 6, 7, 8, 9, 10].map((n) => `brave ${n}`),
    ],
  );
  assert.equal(json.answers.length, 1);
  assert.deepEqual(json.unresponsive_engines, [["brave", "timeout"]]);
});

test("search returns already-interleaved envelopes byte-verbatim", async () => {
  const body = searxBody({
    results: [
      ...[1, 2, 3].flatMap((n) => [
        engineHit("brave", n),
        engineHit("bing", n),
      ]),
    ],
  });

  mockState.handler = () => jsonResponse(body);
  const result = await callTool("search", { query: "q" });
  assert.equal(toolText(result), body);
});

test("search: malformed JSON, redirects, and HTTP errors are tool errors", async () => {
  mockState.handler = () => jsonResponse("{not json");
  await expectToolError("search", { query: "q" }, /malformed searxng response/);
  mockState.handler = () =>
    new Response("", {
      headers: { location: "https://www.google.com/search?q=nix" },
      status: 302,
    });
  resetFetchCount();
  await expectToolError(
    "search",
    { query: "!!g nix" },
    /redirect HTTP 302.*external bangs are not supported/,
  );
  assert.equal(mockState.fetchCount, 1);
  mockState.handler = () => jsonResponse("bad gateway", 502);
  await expectToolError("search", { query: "q" }, /searxng HTTP 502/);
});

test("search rejects what the instance would refuse, drop, or cap", async () => {
  mockState.handler = () => jsonResponse(searxBody({}));

  const rejections: [string, unknown][] = [
    ["categories", ["bogus"]],
    ["categories", [""]],
    ["categories", [" "]],
    ["categories", "science"],
    ["engines", ["bogus"]],
    ["engines", [" brave"]],
    ["engines", [7]],
    ["language", "english"],
    ["language", "zh-Hant"],
    ["pageno", 0],
    ["pageno", 2 ** 53],
    ["pageno", 1e21],
    ["pageno", 1.5],
    ["pageno", "2"],
    // safesearch is no longer a tool parameter; even its formerly valid
    // values are rejected as unknown arguments.
    ["safesearch", 1],
    ["time_range", "decade"],
    ["time_range", "month "],
    ["timeout_limit", 0],
    ["timeout_limit", 15.5],
  ];

  for (const [parameter, value] of rejections) {
    await expectToolError(
      "search",
      { [parameter]: value, query: "q" },
      new RegExp(parameter),
    );
  }

  await expectToolError("search", { query: "" }, /query/);
  await expectToolError("search", { query: 7 }, /query/);
});

test("search rejects a time_range or pageno that would skip every engine, before fetching", async () => {
  mockState.handler = () => {
    throw new Error("unexpected fetch");
  };

  await expectToolError(
    "search",
    { categories: ["it"], query: "home-manager", time_range: "year" },
    /^search: time_range would make SearXNG skip every selected engine \(github\); omit time_range or add an engine that supports it$/,
  );
  await expectToolError(
    "search",
    {
      categories: ["it"],
      query: "!notabang home-manager",
      time_range: "year",
    },
    /time_range would make SearXNG skip every selected engine \(github\)/,
  );
  await expectToolError(
    "search",
    { categories: ["books"], query: "nixos", time_range: "year" },
    /time_range would make SearXNG skip every selected engine \(openlibrary\)/,
  );
  await expectToolError(
    "search",
    { engines: ["wikipedia"], pageno: 2, query: "nixos" },
    /^search: pageno would make SearXNG skip every selected engine \(wikipedia\)/,
  );
});

test("search encodes every parameter 1:1 and unions categories with engines", async () => {
  let captured = "";

  mockState.handler = (url) => {
    assert.ok(url.startsWith(`${SEARXNG}/search?`), url);
    captured = url.slice(`${SEARXNG}/search?`.length);
    return jsonResponse(searxBody({}));
  };

  await callTool("search", {
    categories: ["it", "science"],
    engines: ["arxiv", "brave"],
    language: "pt_BR",
    pageno: 2,
    query: "nixos flake",
    time_range: "month",
    timeout_limit: 7.5,
  });
  const parameters = new URLSearchParams(captured);
  assert.equal(parameters.get("format"), "json");
  assert.equal(parameters.get("q"), "nixos flake");
  assert.equal(parameters.get("categories"), "it,science");
  assert.equal(parameters.get("engines"), "arxiv,brave");
  assert.equal(parameters.get("language"), "pt-BR");
  assert.equal(parameters.get("pageno"), "2");
  // Pinned per request, not left to the instance default.
  assert.equal(parameters.get("safesearch"), "0");
  assert.equal(parameters.get("time_range"), "month");
  assert.equal(parameters.get("timeout_limit"), "7.5");
});

test("rank before capping, preserve engine diversity and namespace collisions", () => {
  const pdf = { engine: "a", url: "https://example.org/file.PDF?q=2" };
  const other = { engine: "b" };

  const results = [
    ...Array.from({ length: 11 }, () => ({ engine: "a" })),
    other,
    pdf,
  ];

  const output = JSON.parse(
    spreadEngineResults(JSON.stringify({ evidence: 42, results }), [
      "application/*",
    ]),
  );

  assert.deepEqual(output.answer.results.slice(0, 2), [pdf, other]);
  assert.equal(output.answer.evidence, 42);
  assert.equal(output.omitted, 2);
});

test(
  "a stored answer is served without refreshing an expired listing or waiting in a busy queue",
  { timeout: 5000 },
  async () => {
    const body = searxBody({ results: [{ title: "t", url: "https://x" }] });
    mockState.handler = () => jsonResponse(body);
    await callTool("search", { query: "warm" });

    await withCleanup(
      async () => {
        mock.timers.enable({
          apis: ["Date"],
          now: Date.now() + LISTING_TTL_MS + 1,
        });
        // One active config permit fills the config backend (limit 1), so a refresh would wait 30s.
        await transaction((tx) =>
          tx.query(
            "INSERT INTO mcp_v1.permits(id,backend,origin,active,expires) VALUES (gen_random_uuid(),'config','',true,clock_timestamp()+interval '1 minute')",
          ),
        );

        mockState.handler = () => {
          throw new Error("unexpected fetch");
        };

        resetFetchCount();
        assert.equal(
          toolText(await callTool("search", { query: "warm" })),
          body,
        );
        assert.equal(mockState.fetchCount, 0);
      },
      async () => {
        mock.timers.reset();
        await transaction((tx) =>
          tx.query("DELETE FROM mcp_v1.permits WHERE backend = 'config'"),
        );
      },
    );
  },
);

test("an expired listing reloads /config on a miss so newly added categories work", async () => {
  const parsed = JSON.parse(fixtureConfig) as {
    categories: string[];
    engines: unknown[];
  };

  const reloadedConfig = JSON.stringify({
    ...parsed,
    categories: [...parsed.categories, "reloaded"],
  });

  const body = searxBody({ results: [{ title: "fresh", url: "https://x" }] });

  await withCleanup(
    async () => {
      mock.timers.enable({
        apis: ["Date"],
        now: Date.now() + LISTING_TTL_MS + 1,
      });

      mockState.handler = (url) => {
        if (url === `${SEARXNG}/config`) return jsonResponse(reloadedConfig);
        assert.ok(url.startsWith(`${SEARXNG}/search?`), url);
        return jsonResponse(body);
      };

      resetFetchCount();

      const result = await callTool("search", {
        categories: ["reloaded"],
        query: "live reload",
      });

      assert.equal(result.isError, undefined);
      assert.equal(toolText(result), body);
      assert.equal(mockState.fetchCount, 2);
    },
    () => {
      mock.timers.reset();
    },
  );
});

test("search mimeTypes forwards pageno, reranks mixed engines, leaves unfiltered untouched, and never caches partial envelopes", async () => {
  const seenUrls: string[] = [];

  const mixedEnvelope = searxBody({
    results: [
      {
        content: "html page",
        engine: "duckduckgo",
        title: "HTML Doc",
        url: "https://example.org/page",
      },
      {
        content: "pdf report",
        engine: "duckduckgo",
        mime_type: "application/pdf",
        title: "PDF Report",
        url: "https://example.org/report",
      },
      {
        content: "csv sheet",
        engine: "brave",
        mime_type: "text/csv",
        title: "CSV Sheet",
        url: "https://example.org/data",
      },
    ],
  });

  mockState.handler = (url) => {
    seenUrls.push(url);
    return jsonResponse(mixedEnvelope);
  };

  resetFetchCount();

  const unfiltered = await callTool("search", {
    pageno: 2,
    query: "reports",
  });

  const unfilteredParsed = JSON.parse(toolText(unfiltered)) as Record<
    string,
    unknown
  >;

  assert.equal(Array.isArray(unfilteredParsed["results"]), true);
  assert.equal(Object.hasOwn(unfilteredParsed, "evidence"), false);

  const filtered = await callTool("search", {
    mimeTypes: ["application/pdf", "text/csv"],
    pageno: 2,
    query: "reports",
  });

  const filteredParsed = JSON.parse(toolText(filtered)) as {
    answer: { results: { title: string }[] };
    evidence: { matches: boolean; verified: boolean }[];
    omitted: number;
  };

  assert.equal(new URL(seenUrls[1] ?? "").searchParams.get("pageno"), "2");
  assert.deepEqual(
    filteredParsed.answer.results.map((item) => item.title),
    ["PDF Report", "CSV Sheet", "HTML Doc"],
  );
  assert.deepEqual(
    filteredParsed.evidence.map((item) => [item.matches, item.verified]),
    [
      [true, false],
      [true, false],
      [false, false],
    ],
  );
  assert.equal(filteredParsed.omitted, 0);

  const partial = searxBody({
    results: [
      {
        engine: "brave",
        mime_type: "application/pdf",
        title: "Partial PDF",
        url: "https://example.org/part.pdf",
      },
    ],
    unresponsive_engines: [["duckduckgo", "timeout"]],
  });

  resetFetchCount();
  mockState.handler = () => jsonResponse(partial);

  for (let attempt = 0; attempt < 2; attempt++) {
    const partialResult = JSON.parse(
      toolText(
        await callTool("search", {
          mimeTypes: ["application/pdf"],
          query: "partial mime",
        }),
      ),
    ) as { answer: { unresponsive_engines: unknown[] } };

    assert.equal(partialResult.answer.unresponsive_engines.length, 1);
  }

  assert.equal(mockState.fetchCount, 2);
});
