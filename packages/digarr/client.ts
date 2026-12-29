// HTTP transports and readiness helpers for digarr-reconcile:
// - DigarrHttpClient talks loopback to Digarr using trusted X-Forwarded-User,
//   reuses the minted session cookie across a reconcile run, and supplies the
//   Origin + X-Digarr-CSRF headers required by Digarr's csrfGuard.
// - JellyfinLookupClient resolves the Jellyfin user ID and music library ID
//   over loopback using MediaBrowser Authorization (required by Jellyfin 12.x).

import { readFileSync } from "node:fs";
import path from "node:path";

import {
  findJellyfinMusicLibraryId,
  findJellyfinUserId,
  isRecord,
  stripTrailingSlashes,
  type TargetRow,
} from "./merge.ts";

export interface AuthStatus {
  authenticated: boolean;
  isAdmin: boolean;
  userId?: number;
}

export interface DigarrTransport {
  authenticate(): Promise<AuthStatus>;
  getHealth(): Promise<Record<string, unknown>>;
  req(method: string, route: string, payload?: unknown): Promise<unknown>;
}

export interface JellyfinIdentity {
  libraryId: string;
  userId: string;
}

export interface JellyfinLookup {
  resolve(username: string, libraryName: string): Promise<JellyfinIdentity>;
}

const SAFE_METHODS = new Set(["GET", "HEAD", "OPTIONS"]);

export const readCredential = (directory: string, name: string): string => {
  let value = readFileSync(path.join(directory, name), "utf8");

  if (value.endsWith("\n")) value = value.slice(0, -1);
  if (value.endsWith("\r")) value = value.slice(0, -1);

  if (value === "" || value.includes("\n") || value.includes("\r")) {
    throw new Error(`invalid credential ${name}`);
  }

  return value;
};

const fetchJson = async (
  method: string,
  url: string,
  headers: Record<string, string>,
  payload: unknown,
  timeoutSec: number,
  onResponse?: (response: Response) => void,
): Promise<unknown> => {
  const response = await fetch(url, {
    ...(payload !== undefined && { body: JSON.stringify(payload) }),
    headers,
    method,
    signal: AbortSignal.timeout(timeoutSec * 1000),
  });

  onResponse?.(response);
  const raw = await response.text();

  if (!response.ok) {
    throw new Error(
      `${method} ${url} -> HTTP ${response.status}: ${raw.slice(0, 400)}`,
    );
  }

  return raw === "" ? undefined : JSON.parse(raw);
};

const extractCookie = (headers: Headers): string | undefined => {
  const raw = headers.getSetCookie();

  for (const entry of raw) {
    const pair = entry.split(";", 1)[0]?.trim();

    if (pair !== undefined && pair.startsWith("digarr_session=")) {
      return pair;
    }
  }

  return undefined;
};

export class DigarrHttpClient implements DigarrTransport {
  private readonly allowedOrigin: string;
  private readonly baseUrl: string;
  private readonly proxyUser: string;
  private sessionCookie: string | undefined;

  constructor(baseUrl: string, allowedOrigin: string, proxyUser: string) {
    this.baseUrl = stripTrailingSlashes(baseUrl);
    this.allowedOrigin = stripTrailingSlashes(allowedOrigin);
    this.proxyUser = proxyUser;
  }

  async authenticate(): Promise<AuthStatus> {
    const raw = await this.req("GET", "/api/v1/auth/status");

    if (!isRecord(raw) || raw["authenticated"] !== true) {
      throw new Error(
        `Digarr proxy auth failed for user ${this.proxyUser}: ${JSON.stringify(raw)}`,
      );
    }

    const userId =
      typeof raw["userId"] === "number" ? raw["userId"] : undefined;

    return {
      authenticated: true,
      isAdmin: raw["isAdmin"] === true,
      ...(userId !== undefined && { userId }),
    };
  }

  async getHealth(): Promise<Record<string, unknown>> {
    const raw = await this.request("GET", "/health", undefined, false, 3);

    if (!isRecord(raw) || raw["status"] !== "ok") {
      throw new Error(`Digarr unhealthy: ${JSON.stringify(raw)}`);
    }

    return raw;
  }

  async req(
    method: string,
    route: string,
    payload?: unknown,
  ): Promise<unknown> {
    return await this.request(method, route, payload, true, 15);
  }

  private async request(
    method: string,
    route: string,
    payload: unknown,
    isAuthed: boolean,
    timeoutSec: number,
  ): Promise<unknown> {
    const normalizedRoute = route.startsWith("/") ? route : `/${route}`;
    const url = `${this.baseUrl}${normalizedRoute}`;
    const headers: Record<string, string> = {};

    if (payload !== undefined) headers["Content-Type"] = "application/json";

    if (isAuthed) {
      headers["X-Forwarded-User"] = this.proxyUser;

      if (this.sessionCookie !== undefined) {
        headers["Cookie"] = this.sessionCookie;
      }

      if (!SAFE_METHODS.has(method.toUpperCase())) {
        headers["Origin"] = this.allowedOrigin;
        headers["X-Digarr-CSRF"] = "1";
      }
    }

    return await fetchJson(
      method,
      url,
      headers,
      payload,
      timeoutSec,
      (response) => {
        const cookie = extractCookie(response.headers);
        if (cookie !== undefined) this.sessionCookie = cookie;
      },
    );
  }
}

const JELLYFIN_AUTH_CLIENT =
  'MediaBrowser Client="digarr-reconcile", Device="nixos", DeviceId="digarr-reconcile", Version="1.0.0"';

export class JellyfinHttpLookup implements JellyfinLookup {
  private readonly apiKey: string;
  private readonly baseUrl: string;

  constructor(baseUrl: string, apiKey: string) {
    this.baseUrl = stripTrailingSlashes(baseUrl);
    this.apiKey = apiKey;
  }

  async resolve(
    username: string,
    libraryName: string,
  ): Promise<JellyfinIdentity> {
    const users = await this.get("/Users");

    if (!Array.isArray(users)) {
      throw new TypeError("Jellyfin /Users returned non-array payload");
    }

    const userId = findJellyfinUserId(users, username);

    if (userId === undefined) {
      throw new Error(`Jellyfin user ${username} not found`);
    }

    const views = await this.get(`/Users/${encodeURIComponent(userId)}/Views`);
    const libraryId = findJellyfinMusicLibraryId(views, libraryName);

    if (libraryId === undefined) {
      throw new Error(`Jellyfin music library ${libraryName} not found`);
    }

    return { libraryId, userId };
  }

  private async get(route: string): Promise<unknown> {
    return await fetchJson(
      "GET",
      `${this.baseUrl}${route}`,
      {
        Accept: "application/json",
        Authorization: `${JELLYFIN_AUTH_CLIENT}, Token="${this.apiKey}"`,
      },
      undefined,
      10,
    );
  }
}

export const asTargetRows = (value: unknown): TargetRow[] => {
  if (!Array.isArray(value)) return [];
  const rows: TargetRow[] = [];

  for (const entry of value) {
    if (
      isRecord(entry) &&
      typeof entry["id"] === "number" &&
      typeof entry["type"] === "string" &&
      typeof entry["name"] === "string"
    ) {
      rows.push({
        config: isRecord(entry["config"]) ? entry["config"] : {},
        enabled: entry["enabled"] !== false,
        id: entry["id"],
        name: entry["name"],
        ...(typeof entry["owned"] === "boolean" && { owned: entry["owned"] }),
        type: entry["type"],
        ...(typeof entry["userId"] === "number" && { userId: entry["userId"] }),
      });
    }
  }

  return rows;
};

export const waitUntil = async <T>(
  label: string,
  probe: () => Promise<T>,
  deadlineSec = 120,
  intervalMs = 1000,
): Promise<T> => {
  const deadline = performance.now() + deadlineSec * 1000;
  let lastError = "";

  while (performance.now() < deadline) {
    const [settled] = await Promise.allSettled([
      (async () => await probe())(),
    ] as const);

    if (settled.status === "fulfilled") return settled.value;

    lastError =
      settled.reason instanceof Error
        ? settled.reason.message
        : String(settled.reason);

    await new Promise((resolve) => setTimeout(resolve, intervalMs));
  }

  throw new Error(`timed out waiting for ${label}: ${lastError}`);
};
