// The `map` tool: a site's links (sitemap + crawler) through the self-hosted
// Firecrawl API. `search` additionally filters the ranked links client-side:
// every whitespace-separated query token must appear in a link's
// percent-decoded URL or title/description.

import { isNonEmptyString, isRecord } from "../ts-lib/guards.ts";
import { fromThrowable, Result } from "../ts-lib/outcome.ts";
import { CACHE_MAX_AGE_MS, cacheKey, cacheRead, cacheWrite } from "./cache.ts";
import {
  assertResolves,
  callApi,
  optionalBoolean,
  optionalInt,
  requireUrl,
} from "./firecrawl-api.ts";

const MAP_LIMIT_MAX = 100_000;
// Sitemaps move slowest of the three tools; 24h.
const DEFAULT_MAX_AGE_MS = 86_400_000;

export const mapDefinition = {
  description:
    "Map a website to a list of its links (sitemap + crawler); " +
    "returns Firecrawl's JSON answer with the links array.",
  inputSchema: {
    additionalProperties: false,
    properties: {
      includeSubdomains: {
        description: "Map subdomains too (default true).",
        type: "boolean",
      },
      limit: {
        description: `Max links, integer 1-${MAP_LIMIT_MAX} (server default 5000).`,
        maximum: MAP_LIMIT_MAX,
        minimum: 1,
        type: "integer",
      },
      maxAge: {
        description:
          "Serve the stored link list when the site was mapped within this " +
          `many ms (default ${DEFAULT_MAX_AGE_MS} = 24h). Stored lists ` +
          "never expire; 0 re-maps and replaces the stored list.",
        maximum: CACHE_MAX_AGE_MS,
        minimum: 0,
        type: "integer",
      },
      search: {
        description:
          "Filter links to those matching this query (case-insensitive; " +
          "every whitespace-separated token must appear in the " +
          "percent-decoded URL or title/description), keeping Firecrawl's " +
          "ranked order. With limit, the fetch window widens to limit*10 " +
          "(max 100000) so filtering has room; the final list holds at " +
          "most limit links.",
        type: "string",
      },
      url: {
        description:
          "Base URL to map; absolute http(s) URL only (a site, never a " +
          "local path).",
        format: "uri",
        type: "string",
      },
    },
    required: ["url"],
    type: "object",
  },
};

export async function map(
  arguments_: Record<string, unknown>,
): Promise<string> {
  const request = mapRequest(arguments_);

  const maxAge =
    optionalInt("map", arguments_, "maxAge", 0, CACHE_MAX_AGE_MS) ??
    DEFAULT_MAX_AGE_MS;

  // Key on the full request (body + client filter) so filtered calls whose
  // body.limit clamps to MAP_LIMIT_MAX never collide on different limits.
  const key = cacheKey("map", request);
  const entry = await cacheRead(key, maxAge);
  const cached = entry.hit;

  if (cached !== null) return cached.payload;

  const json = await callApi("/v2/map", request.body);

  // { success, id, links, warning? }; the answer is passed through whole,
  // warning included, so a base-domain hint never hides from the agent.
  if (!Array.isArray(json.links)) {
    throw new TypeError("map: response carried no links");
  }

  if (json.links.length === 0) await assertResolves("map", request.url);

  const links = request.filter
    ? filterLinks(json.links, request.filter.tokens, request.filter.limit)
    : json.links;

  const payload = JSON.stringify({ ...json, links });

  // A warning means the answer was partial (e.g. base-domain hint); it
  // re-maps next time rather than stick.
  if (!isNonEmptyString(json.warning)) await cacheWrite(entry, payload);

  return payload;
}

// Mirrors upstream v2.11.0 zod: url required; search (string),
// includeSubdomains (boolean, default true) and limit (1..MAP_LIMIT_MAX,
// default 5000) optional. Upstream takes any number for limit; a fractional
// link count means nothing, so it must be an integer here.
function mapRequest(arguments_: Record<string, unknown>) {
  const url = requireUrl("map", arguments_);
  const search = arguments_["search"];

  if (search !== undefined && typeof search !== "string") {
    throw new TypeError("map: search must be a string");
  }

  const includeSubdomains = optionalBoolean(
    "map",
    arguments_,
    "includeSubdomains",
  );

  const limit = optionalInt("map", arguments_, "limit", 1, MAP_LIMIT_MAX);

  const tokens =
    search
      ?.trim()
      .toLowerCase()
      .split(/\s+/)
      .filter((token) => token !== "") ?? [];

  const isFiltering = tokens.length > 0;

  return {
    body: {
      url,
      ...(search !== undefined && { search }),
      ...(includeSubdomains !== undefined && { includeSubdomains }),
      // The filter runs client-side after the ranked list comes back, so a
      // query widens the fetch window to leave it room; without a query the
      // limit passes through untouched.
      ...(limit !== undefined && {
        limit: isFiltering ? Math.min(limit * 10, MAP_LIMIT_MAX) : limit,
      }),
    },
    filter: isFiltering ? { limit, tokens } : null,
    url,
  };
}

const haystack = (link: unknown): string => {
  let raw = "";

  if (typeof link === "string") {
    raw = link;
  } else if (isRecord(link)) {
    raw = [link["url"], link["title"], link["description"]]
      .filter(isNonEmptyString)
      .join(" ");
  }

  const decoded = Result.map(
    fromThrowable(() => decodeURIComponent(raw)),
    (value) => value.toLowerCase(),
  );

  return Result.isSuccess(decoded) ? decoded.success : raw.toLowerCase();
};

// Case-insensitive AND match over the query tokens, against the
// percent-decoded URL plus any title/description Firecrawl attached; the
// ranked order survives, and a limit cuts the matched list.
const filterLinks = (
  links: unknown[],
  tokens: string[],
  limit: number | undefined,
): unknown[] => {
  const matched = links.filter((link) =>
    tokens.every((token) => haystack(link).includes(token)),
  );

  return limit === undefined ? matched : matched.slice(0, limit);
};
