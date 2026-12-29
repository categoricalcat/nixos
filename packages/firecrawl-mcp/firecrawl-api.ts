// Firecrawl API access shared by the scrape and map tools: the HTTP call and
// the request-argument checks both tools apply.

import dns from "node:dns/promises";

import { isNonEmptyString, isRecord } from "../ts-lib/guards.ts";
import { fromPromise, Result } from "../ts-lib/outcome.ts";
import { decodeJsonResult, Schema } from "../ts-lib/schema.ts";
import { attemptSignal, httpError, readBody, scheduled } from "./execution.ts";

const API = (
  process.env["FIRECRAWL_API_URL"] || "http://localhost:24002"
).replace(/\/$/, "");

// Scrape timeout ceiling (slow Playwright scrapes justify 120s). callApi adds
// 5s of fetch-abort headroom so Firecrawl can return its own timeout error
// before Node aborts the request.
export const API_TIMEOUT_MS = 120_000;

// Shapes read from Firecrawl API responses. Non-object bodies (including JSON
// `null`) fall back to {} in callApi so error handling always preserves the
// HTTP status code.
const optionalField = Schema.optionalKey(Schema.Unknown);

const ApiEnvelope = Schema.Struct({
  data: optionalField,
  error: optionalField,
  links: optionalField,
  success: optionalField,
  warning: optionalField,
});

type ApiResponse = typeof ApiEnvelope.Type;

// Firecrawl misreports a host that does not resolve: scrape's SSRF guard
// calls it a private/internal address, and map answers success with no
// links. Called on those failure paths only, so successful calls never pay
// for a lookup; ENOTFOUND (NXDOMAIN) names the real cause, and any other
// outcome (resolved, EAI_AGAIN, ...) leaves Firecrawl's answer standing.
export async function assertResolves(tool: string, url: string): Promise<void> {
  // IPv6 literals keep their brackets in URL.hostname; lookup wants them bare.
  const host = new URL(url).hostname.replaceAll(/^\[|\]$/g, "");

  const outcome = await fromPromise(dns.lookup(host));

  if (
    Result.isFailure(outcome) &&
    isRecord(outcome.failure) &&
    outcome.failure["code"] === "ENOTFOUND"
  ) {
    throw new Error(`${tool}: ${host} does not resolve (ENOTFOUND)`, {
      cause: outcome.failure,
    });
  }
}

export async function callApi(
  path: string,
  body: { url: string },
): Promise<ApiResponse> {
  return scheduled("web", body.url, () => post(path, body));
}

export function optionalBoolean(
  tool: string,
  arguments_: Record<string, unknown>,
  name: string,
): boolean | undefined {
  const value = arguments_[name];

  if (value !== undefined && typeof value !== "boolean") {
    throw new TypeError(`${tool}: ${name} must be a boolean`);
  }

  return value;
}

export function optionalInt(
  tool: string,
  arguments_: Record<string, unknown>,
  name: string,
  min: number,
  max: number,
): number | undefined {
  const value = arguments_[name];

  if (value === undefined) return undefined;

  if (
    typeof value !== "number" ||
    !Number.isSafeInteger(value) ||
    value < min ||
    value > max
  ) {
    throw new Error(
      `${tool}: ${name} must be an integer in [${min}, ${max}], got: ${value}`,
    );
  }

  return value;
}

async function post(path: string, body: unknown): Promise<ApiResponse> {
  const response = await fetch(`${API}${path}`, {
    body: JSON.stringify(body),
    headers: { "Content-Type": "application/json" },
    method: "POST",
    redirect: "manual",
    signal: attemptSignal(API_TIMEOUT_MS + 5000),
  });

  const raw = await readBody(response);
  // An empty/invalid body stays {}; property access stays safe below.
  const parsed = decodeJsonResult(ApiEnvelope, raw);

  const json: ApiResponse = Result.isSuccess(parsed) ? parsed.success : {};

  if (!response.ok || json.success === false) {
    const error = json.error;
    throw httpError(
      response,
      isNonEmptyString(error) ? error : `firecrawl HTTP ${response.status}`,
      "POST",
    );
  }

  return json;
}

const LOCAL_FILE_HINT =
  "local files are read with the file tools, never through Firecrawl";

// Absolute http(s) URL only. Agents ask for `file://` (and bare paths) when
// they want a local file; Firecrawl answers those with an opaque "Bad
// Request", so reject them here with a message that names the right tool.
export function requireUrl(
  tool: string,
  arguments_: Record<string, unknown>,
): string {
  const url = arguments_["url"];

  if (!isNonEmptyString(url)) {
    throw new TypeError(`${tool}: url must be a non-empty string`);
  }

  // `new URL` throws on a non-absolute input. `URL.canParse` is that
  // decision as a boolean, so a bare path is a rejected value rather than
  // a caught exception. The constructor runs only after canParse is true.
  if (!URL.canParse(url)) {
    throw new Error(
      `${tool}: url must be an absolute http(s) URL (${LOCAL_FILE_HINT}), got: ${url}`,
    );
  }

  const parsed = new URL(url);

  if (parsed.username || parsed.password) {
    throw new Error(`${tool}: URL credentials are not allowed`);
  }

  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
    const fileHint = parsed.protocol === "file:" ? `; ${LOCAL_FILE_HINT}` : "";
    throw new Error(
      `${tool}: ${parsed.protocol} is not supported (http and https only)${fileHint}`,
    );
  }

  // WHATWG URL strips surrounding whitespace/control chars and accepts
  // slashless special-scheme URLs like `http:foo`; reject them so we never
  // forward a malformed raw string to Firecrawl.
  if (
    !/^https?:\/\//i.test(url) ||
    url.trim() !== url ||
    /[\t\r\n]/.test(url)
  ) {
    throw new Error(
      `${tool}: url must be an absolute http(s) URL, got: ${url}`,
    );
  }

  return url;
}
