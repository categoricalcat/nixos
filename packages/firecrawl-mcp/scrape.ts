// The `scrape` tool: one URL through the self-hosted Firecrawl API, exposing
// only the options this deployment serves.

import { isNonEmptyString, isRecord } from "../ts-lib/guards.ts";
import { extract, selection } from "./binary.ts";
import {
  CACHE_MAX_AGE_MS,
  cacheHitNote,
  cacheKey,
  cacheRead,
  cacheWrite,
  type Entry,
} from "./cache.ts";
import {
  API_TIMEOUT_MS,
  assertResolves,
  callApi,
  optionalBoolean,
  optionalInt,
  requireUrl,
} from "./firecrawl-api.ts";
import { resource } from "./mime.ts";

// Formats this deployment serves, in schema-enum order. `summary` needs an
// LLM and `audio`/`video`/`redactPII` need fire services this instance does
// not run, so they stay out of the tool.
const SCRAPE_FORMATS = ["markdown", "html", "rawHtml", "links", "images"];
const SCRAPE_TIMEOUT_MIN_MS = 1000;
const WAIT_FOR_MAX_MS = 60_000;
// Pages change slowly; 24h.
const DEFAULT_MAX_AGE_MS = 86_400_000;

export const scrapeDefinition = {
  description:
    "Scrape a single URL and return its markdown (default), or the whole " +
    "document as JSON when formats beyond markdown are requested. Declared PDF and text/data conversions return JSON with provenance.",
  inputSchema: {
    additionalProperties: false,
    properties: {
      excludeTags: {
        description: "CSS selectors of elements to drop.",
        items: { type: "string" },
        type: "array",
      },
      formats: {
        description:
          "Output formats; default markdown. rawHtml is unmodified page " +
          "source (ignores onlyMainContent/includeTags/excludeTags).",
        items: { enum: SCRAPE_FORMATS, type: "string" },
        type: "array",
      },
      includeTags: {
        description: "CSS selectors of elements to keep.",
        items: { type: "string" },
        type: "array",
      },
      maxAge: {
        description:
          "Serve the stored page when it was scraped within this many ms " +
          `(default ${DEFAULT_MAX_AGE_MS} = 24h). Stored pages never ` +
          "expire; 0 always re-scrapes and replaces the stored page.",
        maximum: CACHE_MAX_AGE_MS,
        minimum: 0,
        type: "integer",
      },
      onlyMainContent: {
        description: "Drop boilerplate (default true).",
        type: "boolean",
      },
      segment: {
        description:
          "Requires an approved local resource service. document, page:N (1-based, up to 10 PDF pages), or seconds:START-END (exclusive end, max 900s, audio only). Omit for Firecrawl.",
        type: "string",
      },
      sourceVersion: {
        description:
          "Optional version token (e.g. sha256:... from an earlier segment) to ensure continuation stays on the same resource revision.",
        type: "string",
      },
      timeout: {
        description: `Per-scrape budget in ms, integer ${SCRAPE_TIMEOUT_MIN_MS}-${API_TIMEOUT_MS}.`,
        maximum: API_TIMEOUT_MS,
        minimum: SCRAPE_TIMEOUT_MIN_MS,
        type: "integer",
      },
      url: {
        description:
          "Page to scrape; absolute http(s) URL only (local files are read " +
          "with the file tools, never through Firecrawl).",
        format: "uri",
        type: "string",
      },
      waitFor: {
        description: `Wait ms after load, integer 0-${WAIT_FOR_MAX_MS}; at most half of timeout when both are set.`,
        maximum: WAIT_FOR_MAX_MS,
        minimum: 0,
        type: "integer",
      },
    },
    required: ["url"],
    type: "object",
  },
};

const EMPTY_HTML_SHELL = /^<html><body><\/body><\/html>$/i;

interface ScrapeFacts {
  errorStatus: null | number;
  hasError: boolean;
  hasNonMarkdown: boolean;
  isClean: boolean;
  metaError: unknown;
  requestedFormats: string[];
  warning: unknown;
}

function scrapeFacts(
  data: Record<string, unknown>,
  formats: string[] | undefined,
): ScrapeFacts {
  const metadata = data["metadata"];
  const metaError = isRecord(metadata) ? metadata["error"] : undefined;
  const statusCode = isRecord(metadata) ? metadata["statusCode"] : undefined;
  const warning = data["warning"];
  const requestedFormats = formats ?? ["markdown"];

  const errorStatus =
    typeof statusCode === "number" && statusCode >= 400 ? statusCode : null;

  const hasError = isNonEmptyString(metaError) || errorStatus !== null;

  return {
    errorStatus,
    hasError,
    hasNonMarkdown: requestedFormats.some(
      (format) => format !== "markdown" && Object.hasOwn(data, format),
    ),
    isClean: !hasError && !isNonEmptyString(warning),
    metaError,
    requestedFormats,
    warning,
  };
}

const storeIfClean = async (
  key: Entry,
  payload: string,
  isClean: boolean,
  kind: "J" | "M" = "M",
): Promise<string> => {
  if (isClean) await cacheWrite(key, kind + payload);

  return payload;
};

export async function scrape(
  arguments_: Record<string, unknown>,
): Promise<string> {
  const request = scrapeRequest(arguments_);

  const maxAge =
    optionalInt("scrape", arguments_, "maxAge", 0, CACHE_MAX_AGE_MS) ??
    DEFAULT_MAX_AGE_MS;

  const segmented = segmentExtract(arguments_, request);

  if (segmented !== null) return segmented;

  const key = cacheKey("scrape", { request, routing: 2 });
  const entry = await cacheRead(key, maxAge);
  const cached = entry.hit;

  if (cached !== null) return cachedScrape(cached);

  const json = await callApi("/v2/scrape", request);
  const data = json.data;

  if (!isRecord(data)) {
    throw new Error(`scrape: ${request.url} returned no data`);
  }

  const facts = scrapeFacts(data, request.formats);

  if (isNonEmptyString(json.warning)) {
    facts.warning = json.warning;
    facts.isClean = false;
  }

  if (!facts.hasError) {
    const converted = resource(
      data,
      request.url,
      facts.requestedFormats.some((format) => format !== "markdown") ||
        ["includeTags", "excludeTags", "onlyMainContent", "waitFor"].some(
          (name) => Object.hasOwn(request, name),
        ),
    );

    if (converted !== null) {
      if (!facts.isClean) {
        throw new Error(
          `scrape: degraded conversion (${String(facts.warning)})`,
        );
      }

      return storeIfClean(entry, converted, true, "J");
    }
  }

  const document = await documentPayload(data, entry, facts);

  if (document !== null) return document;

  const markdown = await markdownPayload(data, entry, facts);

  return markdown === null ? emptyScrapeError(request.url, facts) : markdown;
}

function cachedScrape({ ageMs, payload }: NonNullable<Entry["hit"]>) {
  return (
    payload.slice(1) + (payload.startsWith("J") ? "" : cacheHitNote(ageMs))
  );
}

// A returned format requested beyond markdown sends the whole document, so
// no requested format hides behind the markdown text — unless Firecrawl only
// synthesized an empty shell/list alongside metadata.error or HTTP >= 400.
function documentPayload(
  data: Record<string, unknown>,
  key: Entry,
  facts: ScrapeFacts,
): null | Promise<string> {
  const hasContent = facts.requestedFormats.some((format) =>
    hasFormatContent(format, data),
  );

  const skip = !facts.hasNonMarkdown || (!hasContent && facts.hasError);

  // Degraded/error documents re-scrape next time rather than stick.
  return skip
    ? null
    : storeIfClean(key, JSON.stringify(data), facts.isClean, "J");
}

// Firecrawl answers 200/success:true with empty content when an engine fails
// to render; the reason hides in warning/metadata.error/statusCode. Surface
// it instead of handing the agent an empty result.
async function emptyScrapeError(
  url: string,
  facts: ScrapeFacts,
): Promise<string> {
  await assertResolves("scrape", url);

  const reasons = [facts.warning, facts.metaError].filter((reason) =>
    isNonEmptyString(reason),
  );

  if (facts.errorStatus !== null && reasons.length === 0) {
    reasons.push(`HTTP ${facts.errorStatus}`);
  }

  throw new Error(
    `scrape: ${url} returned no content` +
      (reasons.length > 0 ? ` (${reasons.join("; ")})` : ""),
  );
}

function hasFormatContent(
  format: string,
  data: Record<string, unknown>,
): boolean {
  const value = data[format];

  if (format === "html") {
    return isNonEmptyString(value) && !EMPTY_HTML_SHELL.test(value.trim());
  }

  if (format === "links" || format === "images") {
    return Array.isArray(value) && value.length > 0;
  }

  return isNonEmptyString(value);
}

function markdownPayload(
  data: Record<string, unknown>,
  key: Entry,
  facts: ScrapeFacts,
): null | Promise<string> {
  const markdown = data["markdown"];

  if (!isNonEmptyString(markdown)) return null;

  // Degraded renders (e.g. stealthProxy fallback) and HTTP error pages
  // must not silently pass as complete, intended content.
  const notes = [
    ...(isNonEmptyString(facts.warning)
      ? [`[firecrawl warning] ${facts.warning}`]
      : []),
    ...(facts.errorStatus === null
      ? []
      : [`[firecrawl status] HTTP ${facts.errorStatus}`]),
  ];

  // Only a clean, unannotated render is worth storing.
  return storeIfClean(key, [markdown, ...notes].join("\n\n"), facts.isClean);
}

// Mirrors upstream v2.11.0 zod: waitFor int 0..WAIT_FOR_MAX_MS, timeout int
// >= SCRAPE_TIMEOUT_MIN_MS with waitFor <= timeout/2 when both are set.
function scrapeRequest(arguments_: Record<string, unknown>) {
  const url = requireUrl("scrape", arguments_);
  // validateScrapeFormats covers both the non-array and the bad-entry case.
  const formats = arguments_["formats"];
  const includeTags = stringArray(arguments_, "includeTags");
  const excludeTags = stringArray(arguments_, "excludeTags");

  const onlyMainContent = optionalBoolean(
    "scrape",
    arguments_,
    "onlyMainContent",
  );

  const waitFor = optionalInt(
    "scrape",
    arguments_,
    "waitFor",
    0,
    WAIT_FOR_MAX_MS,
  );

  const timeout = optionalInt(
    "scrape",
    arguments_,
    "timeout",
    SCRAPE_TIMEOUT_MIN_MS,
    API_TIMEOUT_MS,
  );

  if (waitFor !== undefined && timeout !== undefined && waitFor > timeout / 2) {
    throw new Error("scrape: waitFor must not exceed half of timeout");
  }

  return {
    url,
    ...(formats !== undefined && { formats: validateScrapeFormats(formats) }),
    ...(includeTags !== undefined && { includeTags }),
    ...(excludeTags !== undefined && { excludeTags }),
    ...(onlyMainContent !== undefined && { onlyMainContent }),
    ...(waitFor !== undefined && { waitFor }),
    ...(timeout !== undefined && { timeout }),
  };
}

function segmentExtract(
  arguments_: Record<string, unknown>,
  request: ReturnType<typeof scrapeRequest>,
): null | Promise<string> {
  const segment = selection(arguments_["segment"]);
  const sourceVersion = arguments_["sourceVersion"];

  if (sourceVersion !== undefined) {
    if (!isNonEmptyString(sourceVersion) || sourceVersion.trim() === "") {
      throw new TypeError("scrape: sourceVersion must be a non-empty string");
    }

    if (!segment) throw new Error("scrape: sourceVersion requires segment");
  }

  if (!segment) return null;

  if (Object.keys(request).some((name) => name !== "url")) {
    throw new Error("segment accepts only url, maxAge and sourceVersion");
  }

  return extract(request.url, segment, sourceVersion);
}

// includeTags/excludeTags only; the tool name in the message is fixed
// accordingly.
function stringArray(
  arguments_: Record<string, unknown>,
  name: string,
): string[] | undefined {
  const value = arguments_[name];
  if (value === undefined) return undefined;

  if (
    !Array.isArray(value) ||
    value.some((entry) => typeof entry !== "string" || entry.trim() === "")
  ) {
    throw new Error(`scrape: ${name} must be an array of non-empty strings`);
  }

  return value;
}

function validateScrapeFormats(formats: unknown): string[] {
  if (
    !Array.isArray(formats) ||
    formats.length === 0 ||
    formats.some(
      (format) =>
        !(typeof format === "string" && SCRAPE_FORMATS.includes(format)),
    )
  ) {
    throw new Error(
      `scrape: formats must be a non-empty array of: ${SCRAPE_FORMATS.join(", ")}`,
    );
  }

  return formats;
}
