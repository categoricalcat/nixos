// Shared HTTP error class, Retry-After parsing, timeout/abort composition,
// JSON fetch client, and monotonic polling helpers.

import { setTimeout as delay } from "node:timers/promises";

import { errorMessage, parseJson, Result } from "./outcome.ts";

export interface FetchJsonOptions {
  readonly headers?: Record<string, string>;
  readonly maxErrorChars?: number;
  readonly method?: string;
  readonly onResponse?: (response: Response) => void;
  readonly payload?: unknown;
  readonly signal?: AbortSignal;
  readonly timeoutMs?: number;
  readonly tolerateStatuses?: readonly number[];
}

export type PollOutcome<T> =
  { done: false; reason: string } | { done: true; value: T };

export class HttpError extends Error {
  readonly method: string;
  readonly retryAfterMs: number;
  readonly status: number;
  readonly url: string;

  constructor(
    method: string,
    url: string,
    status: number,
    message: string,
    retryAfterMs = 0,
  ) {
    super(message);
    this.name = "HttpError";
    this.method = method;
    this.url = url;
    this.status = status;
    this.retryAfterMs = retryAfterMs;
  }
}

export const parseRetryAfterMs = (
  value: null | string,
  time = Date.now(),
): number => {
  if (!value) return 0;
  const trimmed = value.trim();
  const seconds = Number(trimmed);

  if (Number.isFinite(seconds)) {
    return Math.max(0, Math.round(seconds * 1000));
  }

  const parsedDate = Date.parse(trimmed);
  return Number.isFinite(parsedDate) ? Math.max(0, parsedDate - time) : 0;
};

export const combineTimeoutSignal = (
  timeoutMs: number,
  signal?: AbortSignal,
): AbortSignal => {
  const timeout = AbortSignal.timeout(timeoutMs);
  return signal === undefined ? timeout : AbortSignal.any([signal, timeout]);
};

export const fetchJson = async (
  url: string,
  options: FetchJsonOptions = {},
): Promise<unknown> => {
  const {
    headers = {},
    maxErrorChars = 400,
    method = "GET",
    onResponse,
    payload,
    signal,
    timeoutMs = 15_000,
    tolerateStatuses,
  } = options;

  const requestHeaders: Record<string, string> = { ...headers };

  if (payload !== undefined && !Object.hasOwn(requestHeaders, "Content-Type")) {
    requestHeaders["Content-Type"] = "application/json";
  }

  const response = await fetch(url, {
    ...(payload !== undefined && { body: JSON.stringify(payload) }),
    headers: requestHeaders,
    method,
    signal: combineTimeoutSignal(timeoutMs, signal),
  });

  onResponse?.(response);
  const raw = await response.text();

  if (!response.ok) {
    if (tolerateStatuses?.includes(response.status) === true) {
      return undefined;
    }

    const message = `${method} ${url} -> HTTP ${response.status}: ${raw.slice(0, maxErrorChars)}`;

    throw new HttpError(
      method,
      url,
      response.status,
      message,
      parseRetryAfterMs(response.headers.get("retry-after")),
    );
  }

  if (raw === "") return undefined;
  const parsed = parseJson(raw);

  if (Result.isFailure(parsed)) {
    throw new Error(
      `${method} ${url} -> invalid JSON response: ${errorMessage(parsed.failure)}`,
      { cause: parsed.failure },
    );
  }

  return parsed.success;
};

export const pollUntil = async <T>(
  probe: () => Promise<PollOutcome<T>>,
  options: {
    readonly deadlineSec: number;
    readonly intervalMs: number;
    readonly label: string;
    readonly signal?: AbortSignal;
  },
): Promise<T> => {
  const deadline = performance.now() + options.deadlineSec * 1000;
  let lastReason = "";

  while (performance.now() < deadline) {
    const outcome = await probe();
    if (outcome.done) return outcome.value;
    lastReason = outcome.reason;

    await delay(
      options.intervalMs,
      undefined,
      options.signal === undefined ? undefined : { signal: options.signal },
    );
  }

  throw new Error(`timed out waiting for ${options.label}: ${lastReason}`);
};

export const isAuthStatusError = (error: unknown): boolean => {
  return error instanceof HttpError
    ? error.status === 401 || error.status === 403
    : /HTTP 40[13]/.test(errorMessage(error));
};

export const mediaBrowserAuthHeader = (
  clientName: string,
  deviceId: string,
  token?: string,
  version = "1.0.0",
): string => {
  const clientHeader = `MediaBrowser Client="${clientName}", Device="nixos", DeviceId="${deviceId}", Version="${version}"`;

  return token === undefined || token === ""
    ? clientHeader
    : `${clientHeader}, Token="${token}"`;
};
