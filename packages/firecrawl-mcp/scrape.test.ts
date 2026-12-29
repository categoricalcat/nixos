import assert from "node:assert/strict";
import { test } from "node:test";

import { withCleanup } from "../ts-lib/outcome.ts";
import {
  callTool,
  dnsError,
  dnsState,
  expectToolError,
  expectToolErrors,
  FIRECRAWL,
  jsonResponse,
  mockState,
  resolvesEveryHost,
  toolText,
} from "./test-support.ts";

test("scrape returns markdown and appends degraded-render warnings", async () => {
  mockState.handler = (url, init) => {
    assert.equal(url, `${FIRECRAWL}/v2/scrape`);
    const body = JSON.parse(String(init?.body)) as Record<string, unknown>;
    assert.equal(body["url"], "https://example.com");
    return jsonResponse(
      JSON.stringify({
        data: { markdown: "# hi", warning: "fell back to stealthProxy" },
        success: true,
      }),
    );
  };

  const result = await callTool("scrape", { url: "https://example.com" });
  assert.equal(
    toolText(result),
    "# hi\n\n[firecrawl warning] fell back to stealthProxy",
  );
});

test("scrape serializes non-markdown formats as JSON", async () => {
  mockState.handler = () =>
    jsonResponse(
      JSON.stringify({
        data: { links: ["https://a", "https://b"] },
        success: true,
      }),
    );

  const result = await callTool("scrape", {
    formats: ["links"],
    url: "https://example.com",
  });

  assert.equal(
    toolText(result),
    JSON.stringify({ links: ["https://a", "https://b"] }),
  );
});

test("scrape returns the whole document as JSON when formats beyond markdown are requested", async () => {
  const data = { links: ["https://a"], markdown: "# hi" };
  mockState.handler = () =>
    jsonResponse(JSON.stringify({ data, success: true }));

  const result = await callTool("scrape", {
    formats: ["markdown", "links"],
    url: "https://example.com",
  });

  assert.equal(toolText(result), JSON.stringify(data));
});

test("scrape surfaces the render-failure reason instead of an empty result", async () => {
  mockState.handler = () =>
    jsonResponse(
      JSON.stringify({
        data: {
          markdown: "",
          metadata: { error: "playwright unsupported waitFor" },
        },
        success: true,
      }),
    );
  await expectToolError(
    "scrape",
    { url: "https://example.com" },
    /playwright unsupported waitFor/,
  );
});

test("scrape forwards its options and rejects out-of-bounds ones", async () => {
  let captured: unknown;

  mockState.handler = (url, init) => {
    assert.equal(url, `${FIRECRAWL}/v2/scrape`);
    captured = JSON.parse(String(init?.body));
    return jsonResponse(
      JSON.stringify({ data: { markdown: "# ok" }, success: true }),
    );
  };

  await callTool("scrape", {
    excludeTags: ["nav"],
    formats: ["markdown", "rawHtml"],
    includeTags: ["main"],
    onlyMainContent: false,
    timeout: 30_000,
    url: "https://example.com",
    waitFor: 500,
  });
  assert.deepEqual(captured, {
    excludeTags: ["nav"],
    formats: ["markdown", "rawHtml"],
    includeTags: ["main"],
    onlyMainContent: false,
    timeout: 30_000,
    url: "https://example.com",
    waitFor: 500,
  });
  await expectToolErrors("scrape", [
    [{ timeout: 30_000, waitFor: 60_001 }, /waitFor/],
    [{ timeout: 999 }, /timeout/],
    [
      { timeout: 2000, waitFor: 1500 },
      /waitFor must not exceed half of timeout/,
    ],
    [{ formats: [] }, /formats/],
    [{ formats: ["summary"] }, /formats/],
    [{ formats: ["audio"] }, /formats/],
    [{ includeTags: [""] }, /includeTags/],
    [{ onlyMainContent: "yes" }, /onlyMainContent/],
    [{ url: "" }, /url/],
    // Firecrawl answers non-http schemes with a bare "Bad Request"; fail here
    // with an actionable message instead.
    [{ url: "file:///etc/hosts" }, /file: is not supported.*file tools/],
    [{ url: "/home/yi/models.nix" }, /absolute http\(s\) URL.*file tools/],
    [
      { url: "ftp://example.com" },
      /^scrape: ftp: is not supported \(http and https only\)$/,
    ],
    [{ url: "http:foo" }, /absolute http\(s\) URL/],
    [{ url: "  https://example.com  " }, /absolute http\(s\) URL/],
    [{ url: "https://example.com\n" }, /absolute http\(s\) URL/],
  ]);

  await callTool("scrape", { url: "HTTPS://example.com" });
  assert.deepEqual(captured, { url: "HTTPS://example.com" });
});

test("scrape notes HTTP error statuses next to the warning, and nothing for 2xx", async () => {
  const cases: [Record<string, unknown>, string][] = [
    [{ metadata: { statusCode: 404 } }, "# hi\n\n[firecrawl status] HTTP 404"],
    [
      { metadata: { statusCode: 503 }, warning: "partial" },
      "# hi\n\n[firecrawl warning] partial\n\n[firecrawl status] HTTP 503",
    ],
    [{ metadata: { statusCode: 200 } }, "# hi"],
    [{ metadata: { statusCode: "404" } }, "# hi"],
  ];

  for (const [extra, expected] of cases) {
    mockState.handler = () =>
      jsonResponse(
        JSON.stringify({ data: { markdown: "# hi", ...extra }, success: true }),
      );

    // maxAge: 0 — each case re-scrapes the same URL with a fresh status.
    const result = await callTool("scrape", {
      maxAge: 0,
      url: "https://example.com",
    });

    assert.equal(toolText(result), expected, JSON.stringify(extra));
  }
});

const SSRF_EMPTY = JSON.stringify({
  data: {
    markdown: "",
    metadata: {
      error:
        "Blocked insecure target URL: resolves to a private/internal address",
    },
  },
  success: true,
});

test("scrape names an unresolvable host instead of Firecrawl's private-address block", async () => {
  mockState.handler = () => jsonResponse(SSRF_EMPTY);
  dnsState.lookup = () => Promise.reject(dnsError("ENOTFOUND"));

  await withCleanup(
    async () => {
      await expectToolError(
        "scrape",
        { url: "https://nope.invalid/page" },
        /^scrape: nope\.invalid does not resolve \(ENOTFOUND\)$/,
      );
      // Non-markdown formats still synthesize an empty shell/lists alongside the error.
      mockState.handler = () =>
        jsonResponse(
          JSON.stringify({
            data: {
              html: "<html><body></body></html>",
              metadata: {
                error:
                  "Blocked insecure target URL: resolves to a private/internal address",
                statusCode: 403,
              },
            },
            success: true,
          }),
        );
      await expectToolError(
        "scrape",
        { formats: ["html"], url: "https://nope.invalid/page" },
        /^scrape: nope\.invalid does not resolve \(ENOTFOUND\)$/,
      );
      mockState.handler = () =>
        jsonResponse(
          JSON.stringify({
            data: {
              images: [],
              links: [],
              metadata: {
                error:
                  "Blocked insecure target URL: resolves to a private/internal address",
                statusCode: 403,
              },
              rawHtml: "",
            },
            success: true,
          }),
        );
      await expectToolError(
        "scrape",
        {
          formats: ["links", "images", "rawHtml"],
          url: "https://nope.invalid/page",
        },
        /^scrape: nope\.invalid does not resolve \(ENOTFOUND\)$/,
      );
      // Transient resolver failures keep Firecrawl's own reason.
      mockState.handler = () => jsonResponse(SSRF_EMPTY);
      dnsState.lookup = () => Promise.reject(dnsError("EAI_AGAIN"));
      await expectToolError(
        "scrape",
        { url: "https://nope.invalid/page" },
        /returned no content \(Blocked insecure target URL/,
      );
    },
    () => {
      dnsState.lookup = resolvesEveryHost;
    },
  );

  // A resolvable host (a real private address) keeps the SSRF reason.
  // The fixture is HTTP to a ULA on purpose: that is the rejected target.
  await expectToolError(
    "scrape",
    // eslint-disable-next-line sonarjs/no-clear-text-protocols
    { url: "http://[fd00::1]/" },
    /private\/internal address/,
  );
  // eslint-disable-next-line sonarjs/no-hardcoded-ip
  assert.equal(dnsState.lookups.at(-1), "fd00::1");
});

test("scrape keeps empty healthy non-markdown results and non-empty 404 JSON, and surfaces empty HTTP errors", async () => {
  const emptyHealthyLinks = { links: [], metadata: { statusCode: 200 } };
  mockState.handler = () =>
    jsonResponse(JSON.stringify({ data: emptyHealthyLinks, success: true }));

  const healthyResult = await callTool("scrape", {
    formats: ["links"],
    url: "https://example.com",
  });

  assert.equal(toolText(healthyResult), JSON.stringify(emptyHealthyLinks));

  const notFoundWithContent = {
    html: "<h1>Not Found</h1>",
    markdown: "Not Found",
    metadata: { error: "Not Found", statusCode: 404 },
  };

  mockState.handler = () =>
    jsonResponse(JSON.stringify({ data: notFoundWithContent, success: true }));

  const notFoundResult = await callTool("scrape", {
    formats: ["markdown", "html"],
    url: "https://example.com/missing",
  });

  assert.equal(toolText(notFoundResult), JSON.stringify(notFoundWithContent));

  mockState.handler = () =>
    jsonResponse(
      JSON.stringify({
        data: {
          html: "<html><body></body></html>",
          metadata: { statusCode: 404 },
        },
        success: true,
      }),
    );
  await expectToolError(
    "scrape",
    { formats: ["html"], url: "https://example.com/empty-404" },
    /returned no content \(HTTP 404\)/,
  );
});

test("scrape never looks up a host when the scrape succeeds", async () => {
  mockState.handler = () =>
    jsonResponse(JSON.stringify({ data: { markdown: "# ok" }, success: true }));
  dnsState.lookups.length = 0;
  await callTool("scrape", { url: "https://example.com" });
  assert.deepEqual(dnsState.lookups, []);
});

test("scrape preserves HTTP status when Firecrawl returns a JSON null error body", async () => {
  mockState.handler = () => jsonResponse("null", 502);
  await expectToolError(
    "scrape",
    { url: "https://example.com" },
    /firecrawl HTTP 502/,
  );
});

test("scrape validates sourceVersion, segment conflicts, and missing speech model", async () => {
  await expectToolErrors("scrape", [
    [
      { sourceVersion: " ".repeat(3) },
      /sourceVersion must be a non-empty string/,
    ],
    [{ sourceVersion: "sha256:abc" }, /sourceVersion requires segment/],
    [
      { formats: ["html"], segment: "document" },
      /segment accepts only url, maxAge and sourceVersion/,
    ],
    [
      { onlyMainContent: true, segment: "document" },
      /segment accepts only url, maxAge and sourceVersion/,
    ],
    [{ segment: "seconds:0-10" }, /speech_model_unavailable/],
  ]);

  const originalModel = process.env["FIRECRAWL_SPEECH_MODEL"];
  delete process.env["FIRECRAWL_SPEECH_MODEL"];

  await withCleanup(
    async () => {
      await expectToolError(
        "scrape",
        { segment: "seconds:0-1", url: "https://example.com" },
        /speech_model_unavailable/,
      );
    },
    () => {
      if (originalModel === undefined) {
        delete process.env["FIRECRAWL_SPEECH_MODEL"];
      } else {
        process.env["FIRECRAWL_SPEECH_MODEL"] = originalModel;
      }
    },
  );
});
