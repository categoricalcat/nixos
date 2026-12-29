// Pure SearXNG Search-API contract for firecrawl-mcp: parameter types,
// normalizers, query encoding, envelope guards, and transient-failure
// classification. No I/O lives here — search.ts keeps the fetches, and this
// file is imported by it and by the node:test suite.
//
// The contract mirrors the locked SearXNG source (searx/webadapter.py,
// searx/webutils.py): its documented Search API has eight parameters (q,
// categories, language, pageno, time_range, format, safesearch, theme) and
// the query parser additionally reads `engines` and `timeout_limit`.
// `format` is pinned to json (this is a JSON client), `theme` only shapes
// HTML, and `safesearch` is pinned to 0 (this deployment never filters),
// so the tool exposes the other seven. Each tool parameter maps to exactly
// one SearXNG parameter and keeps SearXNG's meaning; the tool accepts what
// the instance accepts and rejects what the instance would refuse, drop
// silently, cap silently, or run with no time budget.

import { isNonEmptyString, isRecord } from "./guards.ts";
import { parseJson } from "./outcome.ts";

const isStringArray = (value: unknown): value is string[] =>
  Array.isArray(value) && value.every((entry) => typeof entry === "string");

// searx/webutils.py VALID_LANGUAGE_CODE. "auto" is accepted alongside it.
const LANGUAGE_CODE = /^[a-z]{2,3}(-[a-zA-Z]{2})?$/;

// Single source for the time_range schema enum and validation; the parser
// accepts exactly these four (parse_time_range).
export const TIME_RANGES = ["day", "month", "week", "year"] as const;

// SearXNG parses pageno with isdigit() and rejects exponent notation with
// HTTP 400, so only safe integers >= 1 rendered as plain digits go out.
export function encodePageno(value: unknown): string {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 1) {
    throw new TypeError(
      `search: pageno must be a safe integer >= 1, got: ${String(value)}`,
    );
  }

  return String(value);
}

export function encodeTimeRange(value: unknown): string {
  if (
    typeof value !== "string" ||
    !(TIME_RANGES as readonly string[]).includes(value)
  ) {
    throw new TypeError(
      `search: time_range must be one of: ${TIME_RANGES.join(", ")}`,
    );
  }

  return value;
}

// SearXNG accepts any float for timeout_limit and silently caps it at
// outgoing.max_request_timeout (15.0, modules/services/ai/searxng/default.nix), while
// 0 times every engine out. Reject outside (0, 15] so nothing runs with no
// time budget or a silently different one. Exported: the tool schema's
// maximum derives from the same constant.
export const MAX_TIMEOUT_LIMIT = 15;

// What the instance's /config states about one engine: its categories,
// whether a category search picks it (enabled), its `!shortcut`, and
// whether its processor keeps it under pageno > 1 (paging) and under a
// time_range (timeRange).
export interface EngineInfo {
  categories: string[];
  enabled: boolean;
  paging: boolean;
  shortcut: string;
  timeRange: boolean;
}

// The fields the retry policy depends on; everything else in the envelope
// passes through to the caller verbatim.
export interface SearxEnvelope {
  hasPayload: boolean;
  unresponsiveEngines: [string, string][];
}

// Category names and engines this instance accepts, from its own /config
// listing; null when the listing is unavailable (then names cannot be
// checked and run unconstrained).
export interface SearxngListing {
  categoryNames: Set<string>;
  engines: Map<string, EngineInfo>;
}

// Whole tool-arguments -> SearXNG query encoding; throws on anything the
// instance would refuse, drop, or cap. An empty name array encodes no
// parameter (SearXNG then applies its defaults), matching the instance's
// own treatment of an empty list.
export function encodeSearchQuery(
  arguments_: Record<string, unknown>,
  listing: null | SearxngListing,
): URLSearchParams {
  const query = arguments_["query"];

  if (!isNonEmptyString(query)) {
    throw new Error("search: query must be a non-empty string");
  }

  // safesearch is pinned to 0 — always off — so the instance's own default
  // or a later settings change can never turn filtering on.
  const parameters = new URLSearchParams({
    format: "json",
    q: query,
    safesearch: "0",
  });

  encodeNames("categories", arguments_["categories"], listing, parameters);
  encodeNames("engines", arguments_["engines"], listing, parameters);

  // Explicit time_range is never silently removed, not even for news-only
  // queries: explicit means explicit.
  const scalarEncoders: [string, (value: unknown) => string][] = [
    ["language", normalizeLanguage],
    ["pageno", encodePageno],
    ["time_range", encodeTimeRange],
    ["timeout_limit", encodeTimeoutLimit],
  ];

  for (const [key, encode] of scalarEncoders) {
    const value = arguments_[key];

    if (value !== undefined) parameters.set(key, encode(value));
  }

  assertSomeEngineRuns(query, arguments_, listing);
  return parameters;
}

// SearXNG's processors skip, without reporting it, every engine that cannot
// honour a time_range or pageno > 1 (processors/abstract.py get_params);
// when that skips them all, the answer is an empty envelope. Selection
// follows webadapter.py parse_generic: explicit engines run even when
// disabled, categories add their enabled engines. Unsure cases are never
// rejected: no listing, a matching `!` bang in the query, or no explicit
// engines or categories (instance preferences pick them).
function assertSomeEngineRuns(
  query: string,
  arguments_: Record<string, unknown>,
  listing: null | SearxngListing,
): void {
  if (listing === null || hasSpecificBang(query, listing)) return;
  const pageno = arguments_["pageno"];

  const filters = [
    ...(arguments_["time_range"] === undefined
      ? []
      : [
          {
            parameter: "time_range",
            runs: (engine: EngineInfo) => engine.timeRange,
          },
        ]),
    ...(typeof pageno === "number" && pageno > 1
      ? [{ parameter: "pageno", runs: (engine: EngineInfo) => engine.paging }]
      : []),
  ];

  if (filters.length === 0) return;
  const explicit = nameSet(arguments_["engines"]);
  const categories = nameSet(arguments_["categories"]);

  const enabledSelected = [...listing.engines].filter(
    ([name, engine]) =>
      explicit.has(name) ||
      (engine.enabled &&
        engine.categories.some((category) => categories.has(category))),
  );

  // Non-tab categories omit disabled_engines in SearXNG's Preferences, so
  // disabled engines in them still run; when no enabled engine matched an
  // explicit category list, reject only if even disabled engines in those
  // categories fail an active filter.
  const selected =
    enabledSelected.length > 0 || categories.size === 0
      ? enabledSelected
      : [...listing.engines].filter(([, engine]) =>
          engine.categories.some((category) => categories.has(category)),
        );

  if (
    selected.length === 0 ||
    selected.some(([, engine]) => filters.every(({ runs }) => runs(engine)))
  ) {
    return;
  }

  const parameters = filters.map(({ parameter }) => parameter).join(" and ");
  throw new Error(
    `search: ${parameters} would make SearXNG skip every selected engine ` +
      `(${selected.map(([name]) => name).join(", ")}); omit ${parameters} ` +
      "or add an engine that supports it",
  );
}

// SearXNG's BangParser (searx/query.py) switches engines only for single-`!`
// whitespace tokens whose normalized suffix names an engine, shortcut, or
// category; `!!` external bangs and unknown `!tokens` fall back to normal
// engine selection.
function hasSpecificBang(query: string, listing: SearxngListing): boolean {
  if (!query.includes("!")) return false;

  const shortcuts = new Set(
    Array.from(listing.engines.values(), (engine) => engine.shortcut),
  );

  return query
    .trim()
    .split(/\s+/)
    .some((token) => {
      if (
        token.length < 2 ||
        !token.startsWith("!") ||
        token.startsWith("!!")
      ) {
        return false;
      }

      const target = token.slice(1).replaceAll(/[-_]/g, " ").toLowerCase();
      return (
        shortcuts.has(target) ||
        listing.engines.has(target) ||
        listing.categoryNames.has(target)
      );
    });
}

const nameSet = (value: unknown) => new Set(isStringArray(value) ? value : []);

export function encodeTimeoutLimit(value: unknown): string {
  if (
    typeof value !== "number" ||
    !Number.isFinite(value) ||
    value <= 0 ||
    value > MAX_TIMEOUT_LIMIT
  ) {
    throw new TypeError(
      `search: timeout_limit must be a finite number in (0, ${MAX_TIMEOUT_LIMIT}], got: ${String(value)}`,
    );
  }

  return String(value);
}

// The one normalization is the locale separator (pt_BR -> pt-BR); every
// other shape is accepted verbatim or rejected, never clamped.
export function normalizeLanguage(value: unknown): string {
  if (value === "auto") return value;
  const code = typeof value === "string" ? value.replaceAll("_", "-") : "";

  if (!LANGUAGE_CODE.test(code)) {
    throw new TypeError(
      `search: language must be "auto" or match ^[a-z]{2,3}(-[a-zA-Z]{2})?$, got: ${String(value)}`,
    );
  }

  return code;
}

// Minimal shape validation on a parsed copy of the response body: the body
// itself is returned to the agent verbatim, so validation covers only
// results/answers/infoboxes/unresponsive_engines.
export function parseSearxEnvelopeBody(body: string): SearxEnvelope {
  const parsed = parseJson(body);

  if (!parsed.ok) {
    throw new Error("search: malformed searxng response (invalid JSON)");
  }

  const json = parsed.value;

  if (!isRecord(json)) {
    throw new Error("search: malformed searxng response (not an object)");
  }

  const results = arrayField(json, "results");
  const answers = arrayField(json, "answers");
  const infoboxes = arrayField(json, "infoboxes");
  const unresponsiveRaw = arrayField(json, "unresponsive_engines");
  return {
    // Plugin-only answers and infoboxes count as payload.
    hasPayload:
      results.length > 0 || answers.length > 0 || infoboxes.length > 0,
    unresponsiveEngines: unresponsiveRaw.filter(
      (entry): entry is [string, string] =>
        Array.isArray(entry) &&
        isNonEmptyString(entry[0]) &&
        isNonEmptyString(entry[1]),
    ),
  };
}

function arrayField(json: Record<string, unknown>, key: string): unknown[] {
  const value = json[key];
  if (value === undefined) return [];

  if (!Array.isArray(value)) {
    throw new TypeError(
      `search: malformed searxng response (${key} is not an array)`,
    );
  }

  return value;
}

function encodeNames(
  kind: "categories" | "engines",
  value: unknown,
  listing: null | SearxngListing,
  parameters: URLSearchParams,
): void {
  if (value === undefined) return;

  if (!isStringArray(value)) {
    throw new TypeError(`search: ${kind} must be an array of strings`);
  }

  const names = value.map((name) => validateName(kind, name, listing));
  // SearXNG unions explicit engines with categories (webadapter.py
  // parse_generic), so both are always forwarded when supplied — one is
  // never a replacement for the other.
  if (names.length > 0) parameters.set(kind, names.join(","));
}

// A name SearXNG would drop silently (empty, whitespace-only, or unlisted
// on this instance) is rejected instead. SearXNG strips each name before
// its lookup (webadapter.py); here a padded name fails the exact listing
// match and is rejected rather than stripped.
function validateName(
  kind: "categories" | "engines",
  name: string,
  listing: null | SearxngListing,
): string {
  if (name.trim() === "") {
    throw new Error(`search: ${kind} entries must be non-empty strings`);
  }

  if (name.includes(",")) {
    // SearXNG splits the parameter on commas; a comma inside one name
    // would silently become two names.
    throw new Error(`search: ${kind} entries must not contain commas`);
  }

  const known =
    kind === "categories" ? listing?.categoryNames : listing?.engines;

  if (known !== undefined && !known.has(name)) {
    throw new Error(
      `search: ${kind} entry is not listed by this instance: ${name}`,
    );
  }

  return name;
}

// unresponsive_engines reasons worth one retry (searx/webutils.py
// exception_classname_to_text): timeouts, CAPTCHA/429/403 blocks,
// suspensions, and the proxy/connection/network/protocol failures of a bad
// Tor circuit. SearXNG round-robins its SOCKS5 proxy pool per request, so a
// retry lands on fresh exit circuits; HTTP, parsing, API, SSL, and crash
// errors would fail the same way again.
const TRANSIENT_ENGINE_ERROR =
  /timeout|too many requests|access denied|suspended|captcha|proxy error|connection error|network error|protocol error/i;

interface ConfigEngine {
  categories: string[];
  enabled: boolean;
  name: string;
  paging: boolean;
  shortcut: string;
  time_range_support: boolean;
}

// GET /config is the only authoritative source of the category and engine
// names this instance accepts; search.ts caches the answer with a TTL so live
// SearXNG config changes propagate without restarting long-lived MCP clients.
export function parseSearxngConfig(json: unknown): SearxngListing {
  if (!isRecord(json)) throw new Error("searxng config: not an object");
  const categories = json["categories"];

  if (!isStringArray(categories)) {
    throw new Error("searxng config: categories must be an array of strings");
  }

  const engines = json["engines"];

  if (!Array.isArray(engines) || !engines.every(isConfigEngine)) {
    throw new TypeError(
      "searxng config: engines must be an array of objects with a name, " +
        "shortcut, categories, and boolean enabled/paging/time_range_support",
    );
  }

  return {
    categoryNames: new Set(categories),
    engines: new Map(
      engines.map((engine) => [
        engine.name,
        {
          categories: engine.categories,
          enabled: engine.enabled,
          paging: engine.paging,
          shortcut: engine.shortcut,
          timeRange: engine.time_range_support,
        },
      ]),
    ),
  };
}

const isConfigEngine = (engine: unknown): engine is ConfigEngine =>
  isRecord(engine) &&
  isNonEmptyString(engine["name"]) &&
  isNonEmptyString(engine["shortcut"]) &&
  isStringArray(engine["categories"]) &&
  typeof engine["enabled"] === "boolean" &&
  typeof engine["paging"] === "boolean" &&
  typeof engine["time_range_support"] === "boolean";

// Retry only when the first envelope carries no payload (plugin answers
// and infoboxes count as payload) and every unresponsive engine failed
// transiently; partial failures and valid zero-result answers are
// returned as they are.
export function shouldRetryEnvelope(envelope: SearxEnvelope): boolean {
  return (
    !envelope.hasPayload &&
    envelope.unresponsiveEngines.length > 0 &&
    envelope.unresponsiveEngines.every(([, reason]) =>
      TRANSIENT_ENGINE_ERROR.test(reason),
    )
  );
}
