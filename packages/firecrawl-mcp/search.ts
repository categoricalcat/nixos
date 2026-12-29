// The `search` tool: queries the local SearXNG JSON API through the 1:1,
// lossless parameter contract in searxng-contract.ts and returns the JSON
// answer spread across engines (each engine keeps its top PER_ENGINE_TOP
// results, round-robin interleaved; everything else verbatim). Firecrawl's
// own searxng adapter
// forwards only query/language/page with categories pinned by env, so it
// cannot serve per-request filters; nothing here calls that path.

import { randomInt } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";

import { isRecord } from "../ts-lib/guards.ts";
import { HttpError } from "../ts-lib/http.ts";
import {
  fromPromise,
  fromThrowable,
  parseJson,
  Result,
  withCleanup,
} from "../ts-lib/outcome.ts";
import { CACHE_MAX_AGE_MS, cacheKey, cacheRead, cacheWrite } from "./cache.ts";
import {
  attemptSignal,
  httpError,
  readBody,
  scheduled,
  work,
} from "./execution.ts";
import { optionalInt } from "./firecrawl-api.ts";
import { evidence, preferences } from "./mime.ts";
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

// Search results churn fastest of the three tools; 1h.
const DEFAULT_MAX_AGE_MS = 3_600_000;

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

const fetchInstanceConfig = async (
  maxAttempts: number,
): Promise<null | SearxngListing> => {
  if (SEARXNG === "") return null;

  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    const result = await fromPromise(
      scheduled("config", "", async () => {
        const response = await fetch(`${SEARXNG}/config`, {
          redirect: "error",
          signal: AbortSignal.timeout(5000),
        });

        if (!response.ok) {
          await response.body?.cancel();
          return null;
        }

        const body = await readBody(response, 2 * 1024 * 1024);

        const listing = Result.flatMap(parseJson(body), (json) =>
          fromThrowable(() => parseSearxngConfig(json)),
        );

        return Result.isSuccess(listing) ? listing.success : null;
      }),
    );

    if (Result.isSuccess(result)) return result.success;

    // Only retry a cold fetch connection failure. Coordinator failures,
    // oversized bodies and malformed replies must not re-enter the queue.
    if (attempt === maxAttempts || !(result.failure instanceof TypeError)) {
      return null;
    }

    await sleep(CONFIG_RETRY_DELAY_MS);
  }

  return null;
};

const refreshListing = async (): Promise<null | SearxngListing> =>
  await withCleanup(
    async () => {
      const fresh = await fetchInstanceConfig(
        listingState.cached === null ? CONFIG_CONNECT_ATTEMPTS : 1,
      );

      if (fresh !== null) {
        listingState.cached = fresh;
        listingState.fetchedAt = Date.now();
      }

      return listingState.cached;
    },
    () => {
      listingState.inFlight = null;
    },
  );

export const instanceListing = async (): Promise<null | SearxngListing> => {
  if (
    listingState.cached !== null &&
    Date.now() - listingState.fetchedAt < LISTING_TTL_MS
  ) {
    return listingState.cached;
  }

  listingState.inFlight ??= work.exit(refreshListing);
  return await listingState.inFlight;
};

export const searchDefinition = (listing: null | SearxngListing) => ({
  description:
    "Search the web via the local SearXNG. Except mimeTypes, async and maxAge, parameters map 1:1 " +
    "to SearXNG's Search API and keeps its meaning: categories and " +
    "engines are unioned, time_range always applies, language is " +
    "'auto' or e.g. en / pt-BR, pageno >= 1, " +
    `timeout_limit caps engine seconds in (0, ${MAX_TIMEOUT_LIMIT}], ` +
    "and safesearch stays off (pinned to 0). SearXNG skips engines " +
    "lacking time_range or paging support; a time_range or pageno > 1 " +
    "that would skip every selected engine is rejected. " +
    "The response is SearXNG's JSON answer spread across engines: " +
    `each engine keeps its top ${PER_ENGINE_TOP} results, round-robin ` +
    "interleaved so every engine reaches the head of the list; answers, " +
    "infoboxes, suggestions, corrections, unresponsive_engines verbatim.",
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
      maxAge: {
        description:
          "Serve the stored answer when it was fetched within this many " +
          `ms (default ${DEFAULT_MAX_AGE_MS} = 1h). Stored answers never ` +
          "expire; 0 re-queries and replaces the stored answer.",
        maximum: CACHE_MAX_AGE_MS,
        minimum: 0,
        type: "integer",
      },
      mimeTypes: {
        description:
          "Prefer likely types within engines. 1–32 exact types, type/* or */*. Returns {answer,evidence,omitted}. Hints are unverified. Paging remains upstream.",
        items: { type: "string" },
        type: "array",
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

// High-volume engines (brave, duckduckgo) would otherwise drown out every
// other engine in the merged envelope: cap each at its top PER_ENGINE_TOP
// hits (envelope order is SearXNG's score order) and round-robin the
// buckets in first-appearance order, so slot 1..N cycles engines before any
// engine's next hit and every engine reaches the head of the list. Bodies
// already interleaved within the cap return byte-identical, without a
// re-serialization round-trip.
export const PER_ENGINE_TOP = 10;

const engineOf = (item: unknown): string => {
  return isRecord(item) &&
    typeof item["engine"] === "string" &&
    item["engine"] !== ""
    ? item["engine"]
    : "";
};

function engineBuckets(results: unknown[], types?: string[]) {
  const buckets = new Map<string, { other: unknown[]; preferred: unknown[] }>();

  for (const item of results) {
    const engine = engineOf(item);
    let bucket = buckets.get(engine);

    if (!bucket) {
      bucket = { other: [], preferred: [] };
      buckets.set(engine, bucket);
    }

    if (bucket.preferred.length === PER_ENGINE_TOP) continue;

    const group =
      types && evidence(item, types).matches ? bucket.preferred : bucket.other;

    if (group.length < PER_ENGINE_TOP) group.push(item);
  }

  return Array.from(buckets.values(), ({ other, preferred }) => [
    ...preferred,
    ...other,
  ]);
}

export const spreadEngineResults = (body: string, types?: string[]): string => {
  // search() validates the envelope with parseSearxEnvelopeBody before this.
  const json: unknown = JSON.parse(body);
  if (!isRecord(json) || !Array.isArray(json["results"])) return body;

  const results = json["results"];
  const buckets = engineBuckets(results, types);
  const kept: unknown[] = [];

  for (let round = 0; round < PER_ENGINE_TOP; round += 1) {
    let added = 0;

    for (const bucket of buckets) {
      const item = bucket[round];

      if (item === undefined) {
        continue;
      }

      kept.push(item);
      added += 1;
    }

    if (added === 0) break;
  }

  if (types) {
    return JSON.stringify({
      answer: { ...json, results: kept },
      evidence: kept.map((item) => evidence(item, types)),
      omitted: results.length - kept.length,
    });
  }

  const isUnchanged =
    kept.length === results.length &&
    kept.every((item, index) => item === results[index]);

  return isUnchanged ? body : JSON.stringify({ ...json, results: kept });
};

export async function search(
  arguments_: Record<string, unknown>,
): Promise<string> {
  if (SEARXNG === "") throw new Error("search: SEARXNG_URL is not configured");
  const { mimeTypes, ...upstream } = arguments_;
  const types = preferences(mimeTypes);

  const maxAge =
    optionalInt("search", arguments_, "maxAge", 0, CACHE_MAX_AGE_MS) ??
    DEFAULT_MAX_AGE_MS;

  // A hit is validated against the current fresh listing (if any) and never
  // waits for a /config refresh, which could queue behind upstream work; when
  // the listing is expired, skip pre-cache name validation so a miss or
  // maxAge: 0 can reload live config changes before validating.
  const freshKnown =
    listingState.cached !== null &&
    Date.now() - listingState.fetchedAt < LISTING_TTL_MS
      ? listingState.cached
      : null;

  const searchParameters = encodeSearchQuery(upstream, freshKnown);
  // encodeSearchQuery only ever .set()s names, so fromEntries cannot
  // collapse duplicates; canonicalJson's key sort canonicalizes the rest.
  const query = Object.fromEntries(searchParameters);
  const key = cacheKey("search", types ? { query, ranking: 1, types } : query);
  const entry = await cacheRead(key, maxAge);
  const cached = entry.hit;

  if (cached !== null) return cached.payload;

  const signal = work.getStore()?.signal;
  signal?.throwIfAborted();
  const listing = await instanceListing();
  signal?.throwIfAborted();
  // The encoding never depends on the listing; a refreshed one only
  // re-validates names and engine coverage.
  if (listing !== freshKnown) encodeSearchQuery(upstream, listing);

  const { body, envelope } = await queryWithRetry(searchParameters, signal);
  const payload = spreadEngineResults(body, types);

  // An answer with unresponsive engines is partial; it re-queries next
  // time rather than stick.
  if (envelope.unresponsiveEngines.length === 0) {
    await cacheWrite(entry, payload);
  }

  return payload;
}

async function querySearx(searchParameters: URLSearchParams): Promise<string> {
  return scheduled("search", "", () => searchAttempt(searchParameters));
}

async function queryWithRetry(
  searchParameters: URLSearchParams,
  signal: AbortSignal | undefined,
) {
  let isRetried = false;
  const first = await fromPromise(querySearx(searchParameters));
  let body: string;

  if (Result.isSuccess(first)) {
    body = first.success;
  } else {
    const error = first.failure;

    if (
      !(error instanceof HttpError) ||
      ![429, 502, 503, 504].includes(error.status)
    ) {
      throw error;
    }

    const wait = error.retryAfterMs;
    if (wait > 5000) throw error;
    await sleep(Math.max(wait, 250) + randomInt(250), undefined, { signal });
    isRetried = true;
    body = await querySearx(searchParameters);
  }

  let envelope = parseSearxEnvelopeBody(body);

  if (!isRetried && shouldRetryEnvelope(envelope)) {
    await sleep(randomInt(100, 300), undefined, { signal });
    body = await querySearx(searchParameters);
    // The retried body passes the same shape validation (throws on malformed).
    envelope = parseSearxEnvelopeBody(body);
  }

  return { body, envelope };
}

async function searchAttempt(searchParameters: URLSearchParams) {
  const response = await fetch(`${SEARXNG}/search?${searchParameters}`, {
    // Never follow external-bang redirects (!!g, !!) outside SearXNG / Tor.
    redirect: "manual",
    // SearXNG caps engine waits at max_request_timeout (15s); 20s per attempt
    // bounds a hung fetch while leaving headroom for a single retry.
    signal: attemptSignal(20_000),
  });

  if (response.status >= 300 && response.status < 400) {
    await response.body?.cancel();
    throw new Error(
      `search: searxng returned redirect HTTP ${response.status} ` +
        "(external bangs are not supported)",
    );
  }

  if (!response.ok) {
    await response.body?.cancel();
    throw httpError(response, `searxng HTTP ${response.status}`);
  }

  return await readBody(response);
}
