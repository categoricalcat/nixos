// Thin Jellyfin v12.4 REST client and readiness polling helpers.

import { setTimeout as delay } from "node:timers/promises";

import { isRecord } from "../ts-lib/guards.ts";
import {
  fetchJson,
  isAuthStatusError,
  mediaBrowserAuthHeader,
  type PollOutcome,
  pollUntil,
} from "../ts-lib/http.ts";
import {
  errorMessage,
  fromAsync,
  fromPromise,
  Result,
} from "../ts-lib/outcome.ts";
import {
  stripLeadingSlashes,
  stripTrailingSlashes,
} from "../ts-lib/strings.ts";

export interface Client {
  health(timeoutSec?: number): Promise<string>;
  req(
    method: string,
    endpoint: string,
    options?: RequestOptions,
  ): Promise<unknown>;
  setToken(token: string): void;
}

export interface RequestOptions {
  authenticated?: boolean;
  payload?: unknown;
  timeoutSec?: number;
}

const CLIENT = "jellyfin-reconcile";

export class JellyfinClient implements Client {
  base: string;
  token: string;

  constructor(baseUrl: string, token: string) {
    this.base = stripTrailingSlashes(baseUrl);
    this.token = token;
  }

  async health(timeoutSec = 5): Promise<string> {
    const response = await fetch(`${this.base}/health`, {
      signal: AbortSignal.timeout(timeoutSec * 1000),
    });

    const raw = await response.text();
    if (!response.ok) throw new Error(`GET /health -> HTTP ${response.status}`);
    return raw.trim();
  }

  async req(
    method: string,
    endpoint: string,
    options: RequestOptions = {},
  ): Promise<unknown> {
    const { authenticated = true, payload, timeoutSec = 15 } = options;
    const url = `${this.base}/${stripLeadingSlashes(endpoint)}`;

    const headers: Record<string, string> = {
      Accept: "application/json",
      "Content-Type": "application/json",
    };

    if (!authenticated || this.token !== "") {
      headers["Authorization"] = mediaBrowserAuthHeader(
        CLIENT,
        CLIENT,
        authenticated ? this.token : undefined,
      );
    }

    return fetchJson(url, {
      headers,
      method,
      payload,
      timeoutMs: timeoutSec * 1000,
    });
  }

  setToken(token: string): void {
    this.token = token;
  }
}

const probePublicReady = async (
  client: Client,
): Promise<PollOutcome<Record<string, unknown>>> => {
  // SetupServer serves /health as "Degraded" during migrations; only the
  // live Jellyfin host responds "Healthy".
  const status = await client.health(5);

  if (status !== "Healthy") {
    return { done: false, reason: `/health returned ${status}` };
  }

  const info = await client.req("GET", "System/Info/Public", {
    authenticated: false,
    timeoutSec: 5,
  });

  return isRecord(info)
    ? { done: true, value: info }
    : { done: false, reason: "non-object System/Info/Public response" };
};

export const waitPublicReady = async (
  client: Client,
  deadlineSec = 180,
): Promise<Record<string, unknown>> =>
  pollUntil(
    async () => {
      const outcome = await fromPromise(probePublicReady(client));

      return Result.isSuccess(outcome)
        ? outcome.success
        : { done: false, reason: errorMessage(outcome.failure) };
    },
    {
      deadlineSec,
      intervalMs: 1000,
      label: "Jellyfin /System/Info/Public",
    },
  );

// Wait for an in-process /System/Restart to drop out of Healthy (bounded so a
// sub-200ms bounce never hangs), then wait for the restarted host to return.
export const waitRestartComplete = async (
  client: Client,
  shutdownObserveSec = 10,
  readyDeadlineSec = 120,
): Promise<void> => {
  const shutdownDeadline = performance.now() + shutdownObserveSec * 1000;

  while (performance.now() < shutdownDeadline) {
    const status = await fromAsync(() => client.health(2));
    if (Result.isFailure(status) || status.success !== "Healthy") break;
    await delay(200);
  }

  await waitPublicReady(client, readyDeadlineSec);
};

export const waitAuthenticatedReady = async (
  client: Client,
  deadlineSec = 120,
  authGraceSec = 20,
): Promise<void> => {
  const authGrace = performance.now() + authGraceSec * 1000;

  await pollUntil<undefined>(
    async () => {
      const outcome = await fromAsync(() =>
        client.req("GET", "System/Configuration", { timeoutSec: 5 }),
      );

      if (Result.isSuccess(outcome)) return { done: true, value: undefined };
      const message = errorMessage(outcome.failure);

      if (
        isAuthStatusError(outcome.failure) &&
        performance.now() >= authGrace
      ) {
        throw outcome.failure;
      }

      return { done: false, reason: message };
    },
    {
      deadlineSec,
      intervalMs: 1000,
      label: "authenticated Jellyfin API",
    },
  );
};
