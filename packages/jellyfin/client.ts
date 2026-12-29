// Thin Jellyfin v12.4 REST client and readiness polling helpers.

import {
  isRecord,
  stripLeadingSlashes,
  stripTrailingSlashes,
} from "./guards.ts";
import { errorMessage, fromAsync, fromPromise } from "./outcome.ts";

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

const AUTH_CLIENT_HEADER =
  'MediaBrowser Client="jellyfin-reconcile", Device="nixos", DeviceId="jellyfin-reconcile", Version="1.0.0"';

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

    if (authenticated && this.token !== "") {
      headers["Authorization"] = `${AUTH_CLIENT_HEADER}, Token="${this.token}"`;
    } else if (!authenticated) {
      headers["Authorization"] = AUTH_CLIENT_HEADER;
    }

    const response = await fetch(url, {
      ...(payload !== undefined && { body: JSON.stringify(payload) }),
      headers,
      method,
      signal: AbortSignal.timeout(timeoutSec * 1000),
    });

    const raw = await response.text();

    if (!response.ok) {
      throw new Error(
        `${method} ${url} -> HTTP ${response.status}: ${raw.slice(0, 400)}`,
      );
    }

    return raw === "" ? undefined : JSON.parse(raw);
  }

  setToken(token: string): void {
    this.token = token;
  }
}

const delay = async (milliseconds: number): Promise<void> =>
  new Promise((resolve) => setTimeout(resolve, milliseconds));

type PollOutcome<T> =
  { done: false; reason: string } | { done: true; value: T };

const pollUntil = async <T>(
  probe: () => Promise<PollOutcome<T>>,
  options: { deadlineSec: number; intervalMs: number; label: string },
): Promise<T> => {
  const deadline = performance.now() + options.deadlineSec * 1000;
  let lastReason = "";

  while (performance.now() < deadline) {
    const outcome = await probe();
    if (outcome.done) return outcome.value;
    lastReason = outcome.reason;
    await delay(options.intervalMs);
  }

  throw new Error(`timed out waiting for ${options.label}: ${lastReason}`);
};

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

      return outcome.ok
        ? outcome.value
        : { done: false, reason: errorMessage(outcome.error) };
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
    if (!status.ok || status.value !== "Healthy") break;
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

      if (outcome.ok) return { done: true, value: undefined };
      const message = errorMessage(outcome.error);

      if (/HTTP 40[13]/.test(message) && performance.now() >= authGrace) {
        throw outcome.error;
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
