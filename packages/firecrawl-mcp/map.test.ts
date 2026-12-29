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

test("map without search forwards its options and returns the answer verbatim", async () => {
  const answer = JSON.stringify({
    id: "map-1",
    links: ["https://nixos.org", "https://nixos.org/manual"],
    success: true,
    warning:
      "Only 2 result(s) found. For broader coverage, try mapping the base domain: nixos.org",
  });

  let captured: unknown;

  mockState.handler = (url, init) => {
    assert.equal(url, `${FIRECRAWL}/v2/map`);
    captured = JSON.parse(String(init?.body));
    return jsonResponse(answer);
  };

  const result = await callTool("map", {
    includeSubdomains: false,
    limit: 10,
    url: "https://nixos.org",
  });

  assert.deepEqual(captured, {
    includeSubdomains: false,
    limit: 10,
    url: "https://nixos.org",
  });
  assert.equal(toolText(result), answer);
});

test("map search filters on every token, widens the fetch window, and cuts to limit", async () => {
  const answer = JSON.stringify({
    id: "map-2",
    links: [
      { url: "https://nixos.org/manual" },
      { url: "https://nixos.org/download" },
      { url: "https://nixos.org/manual%20install" },
      "https://nixos.org/manual/install",
      { title: "Manual Install Guide", url: "https://wiki.example/" },
      { description: "unrelated", url: "https://x.example/" },
    ],
    success: true,
  });

  let captured: unknown;

  mockState.handler = (_url, init) => {
    captured = JSON.parse(String(init?.body));
    return jsonResponse(answer);
  };

  const result = await callTool("map", {
    limit: 2,
    search: "manual install",
    url: "https://nixos.org",
  });

  assert.deepEqual(captured, {
    limit: 20,
    search: "manual install",
    url: "https://nixos.org",
  });
  assert.deepEqual(JSON.parse(toolText(result)).links, [
    { url: "https://nixos.org/manual%20install" },
    "https://nixos.org/manual/install",
  ]);
});

test("map search without a limit returns every match and forwards no limit", async () => {
  const answer = JSON.stringify({
    id: "map-3",
    links: [
      { url: "https://nixos.org/manual" },
      { url: "https://nixos.org/download" },
      "https://nixos.org/manual/install",
    ],
    success: true,
  });

  let captured: unknown;

  mockState.handler = (_url, init) => {
    captured = JSON.parse(String(init?.body));
    return jsonResponse(answer);
  };

  const result = await callTool("map", {
    search: "manual",
    url: "https://nixos.org",
  });

  assert.deepEqual(captured, {
    search: "manual",
    url: "https://nixos.org",
  });
  assert.deepEqual(JSON.parse(toolText(result)).links, [
    { url: "https://nixos.org/manual" },
    "https://nixos.org/manual/install",
  ]);
});

test("map search with zero matches returns empty links without a DNS lookup", async () => {
  mockState.handler = () =>
    jsonResponse(
      JSON.stringify({ links: [{ url: "https://a.example/" }], success: true }),
    );
  dnsState.lookups.length = 0;

  const result = await callTool("map", {
    search: "zzz-no-match",
    url: "https://example.com",
  });

  assert.deepEqual(JSON.parse(toolText(result)).links, []);
  assert.deepEqual(dnsState.lookups, []);
});

test("map rejects out-of-bounds limits and bad types", async () => {
  mockState.handler = () =>
    jsonResponse(JSON.stringify({ links: [], success: true }));
  await expectToolErrors("map", [
    [{ limit: 0 }, /limit/],
    [{ limit: 100_001 }, /limit/],
    [{ limit: 1.5 }, /limit/],
    [{ limit: "50" }, /limit/],
    [{ includeSubdomains: "no" }, /includeSubdomains/],
    [{ search: 7 }, /search/],
    [{ url: "" }, /url/],
    [{ url: "file:///etc/hosts" }, /file: is not supported.*file tools/],
    [{ url: "/home/yi/models.nix" }, /absolute http\(s\) URL.*file tools/],
    [
      { url: "ftp://example.com" },
      /^map: ftp: is not supported \(http and https only\)$/,
    ],
    [{ url: "http:foo" }, /absolute http\(s\) URL/],
    [{ url: "  https://example.com  " }, /absolute http\(s\) URL/],
    [{ url: "https://example.com\n" }, /absolute http\(s\) URL/],
  ]);
});

test("map: empty links from an unresolvable host name the DNS failure", async () => {
  const empty = JSON.stringify({ id: "m", links: [], success: true });
  mockState.handler = () => jsonResponse(empty);
  dnsState.lookup = () => Promise.reject(dnsError("ENOTFOUND"));

  await withCleanup(
    async () => {
      await expectToolError(
        "map",
        { url: "https://nope.invalid" },
        /^map: nope\.invalid does not resolve \(ENOTFOUND\)$/,
      );
    },
    () => {
      dnsState.lookup = resolvesEveryHost;
    },
  );

  // A resolvable host with no links is a valid, verbatim answer.
  const result = await callTool("map", { url: "https://example.com" });
  assert.equal(toolText(result), empty);
});

test("map never looks up a host when links come back", async () => {
  mockState.handler = () =>
    jsonResponse(JSON.stringify({ links: ["https://a"], success: true }));
  dnsState.lookups.length = 0;
  await callTool("map", { url: "https://example.com" });
  assert.deepEqual(dnsState.lookups, []);
});

test("map: a response without links is a tool error", async () => {
  mockState.handler = () => jsonResponse(JSON.stringify({ success: true }));
  await expectToolError("map", { url: "https://example.com" }, /no links/);
});
