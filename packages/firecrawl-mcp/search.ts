// The `search` tool: queries the local SearXNG JSON API through the 1:1,
// lossless parameter contract in searxng-contract.ts and returns SearXNG's
// whole JSON answer verbatim. Firecrawl's own searxng adapter forwards only
// query/language/page with categories pinned by env, so it cannot serve
// per-request filters; nothing here calls that path.

import {
  encodeSearchQuery,
  MAX_TIMEOUT_LIMIT,
  parseSearxEnvelopeBody,
  parseSearxngConfig,
  type SearxngListing,
  shouldRetryEnvelope,
  TIME_RANGES,
} from "./searxng-contract.ts";

const SEARXNG = (process.env["SEARXNG_URL"] || "").replace(/\/$/, "");

// The instance's accepted category/engine names, read from GET /config and
// cached for LISTING_TTL_MS so long-lived stdio MCP sessions (Cursor, Claude
// Code) pick up live SearXNG config changes without restarting. Cold-start
// connect errors (e.g. searx.service mid-init right after a NixOS switch) are
// retried for a brief window; HTTP/parse errors and warm refresh failures do
// not sleep, and a failed refresh keeps the last good listing.
export const LISTING_TTL_MS = 60_000;
const CONFIG_CONNECT_ATTEMPTS = 8;
const CONFIG_RETRY_DELAY_MS = 500;

const listingState: {
  cached: null | SearxngListing;
  fetchedAt: number;
  inFlight: null | Promise<null | SearxngListing>;
} = {
  cached: null,
  fetchedAt: 0,
  inFlight: null,
};

const sleep = (ms: number) =>
  new Promise<void>((resolve) => {
    setTimeout(resolve, ms);
  });

const fetchConfigResponse = async (
  maxAttempts: number,
): Promise<null | Response> => {
  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    try {
      return await fetch(`${SEARXNG}/config`, {
        signal: AbortSignal.timeout(5000),
      });
    } catch {
      if (attempt < maxAttempts) await sleep(CONFIG_RETRY_DELAY_MS);
    }
  }

  return null;
};

const fetchInstanceConfig = async (
  maxAttempts: number,
): Promise<null | SearxngListing> => {
  if (SEARXNG === "") return null;
  const response = await fetchConfigResponse(maxAttempts);
  if (response === null || !response.ok) return null;

  try {
    const json: unknown = await response.json();
    return parseSearxngConfig(json);
  } catch {
    return null;
  }
};

const refreshListing = async (): Promise<null | SearxngListing> => {
  try {
    const fresh = await fetchInstanceConfig(
      listingState.cached === null ? CONFIG_CONNECT_ATTEMPTS : 1,
    );

    if (fresh !== null) {
      listingState.cached = fresh;
      listingState.fetchedAt = Date.now();
    }

    return listingState.cached;
  } finally {
    listingState.inFlight = null;
  }
};

export const instanceListing = async (): Promise<null | SearxngListing> => {
  if (
    listingState.cached !== null &&
    Date.now() - listingState.fetchedAt < LISTING_TTL_MS
  ) {
    return listingState.cached;
  }

  listingState.inFlight ??= refreshListing();
  return await listingState.inFlight;
};

export const searchDefinition = (listing: null | SearxngListing) => ({
  description:
    "Search the web via the local SearXNG. Every parameter maps 1:1 " +
    "to SearXNG's Search API and keeps its meaning: categories and " +
    "engines are unioned, time_range always applies, language is " +
    "'auto' or e.g. en / pt-BR, pageno >= 1, " +
    `timeout_limit caps engine seconds in (0, ${MAX_TIMEOUT_LIMIT}], ` +
    "and safesearch stays off (pinned to 0). SearXNG skips engines " +
    "lacking time_range or paging support; a time_range or pageno > 1 " +
    "that would skip every selected engine is rejected. " +
    "The response is " +
    "SearXNG's whole JSON answer verbatim: results plus answers, " +
    "infoboxes, suggestions, corrections, unresponsive_engines.",
  inputSchema: {
    additionalProperties: false,
    properties: {
      categories: {
        description:
          "Result categories; names the instance lists at GET /config. " +
          "Unlisted names are rejected, not dropped.",
        // The enum constrains the items, so it lives there.
        items: {
          ...(listing !== null && { enum: [...listing.categoryNames] }),
          type: "string",
        },
        type: "array",
      },
      engines: {
        description:
          "Engine names from the instance's GET /config listing (not " +
          "shortcuts); unioned with categories, never a replacement for them.",
        items: { type: "string" },
        type: "array",
      },
      language: {
        description: "'auto', or a code like en / pt-BR (pt_BR accepted).",
        type: "string",
      },
      pageno: {
        description:
          "1-indexed result page (safe integer); pages > 1 skip engines " +
          "without paging.",
        minimum: 1,
        type: "integer",
      },
      query: {
        description: "Search query, passed through unchanged.",
        minLength: 1,
        type: "string",
      },
      time_range: {
        description:
          "Restrict results to this period; always applies, and skips " +
          "engines without time_range support.",
        enum: [...TIME_RANGES],
        type: "string",
      },
      timeout_limit: {
        description:
          `Max seconds engines may take, finite in (0, ${MAX_TIMEOUT_LIMIT}]; ` +
          `the instance caps above ${MAX_TIMEOUT_LIMIT} and times every ` +
          "engine out at 0.",
        exclusiveMinimum: 0,
        maximum: MAX_TIMEOUT_LIMIT,
        type: "number",
      },
    },
    required: ["query"],
    type: "object",
  },
});

export async function search(
  arguments_: Record<string, unknown>,
): Promise<string> {
  if (SEARXNG === "") throw new Error("search: SEARXNG_URL is not configured");
  const listing = await instanceListing();
  const searchParameters = encodeSearchQuery(arguments_, listing);
  let body = await querySearx(searchParameters);

  if (shouldRetryEnvelope(parseSearxEnvelopeBody(body))) {
    // SearXNG round-robins its Tor SOCKS5 pool per request, so a single
    // retry lands on fresh exit circuits when every engine hit a
    // transient error.
    body = await querySearx(searchParameters);
    // The retried body passes the same shape validation (throws on malformed).
    parseSearxEnvelopeBody(body);
  }

  return body;
}

async function querySearx(searchParameters: URLSearchParams): Promise<string> {
  const response = await fetch(`${SEARXNG}/search?${searchParameters}`, {
    // Never follow external-bang redirects (!!g, !!) outside SearXNG / Tor.
    redirect: "manual",
    // SearXNG caps engine waits at max_request_timeout (15s); 20s per attempt
    // bounds a hung fetch while leaving headroom for a single retry.
    signal: AbortSignal.timeout(20_000),
  });

  if (response.status >= 300 && response.status < 400) {
    throw new Error(
      `search: searxng returned redirect HTTP ${response.status} ` +
        "(external bangs are not supported)",
    );
  }

  if (!response.ok) throw new Error(`searxng HTTP ${response.status}`);
  return await response.text();
}
