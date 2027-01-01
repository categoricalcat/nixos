// Servarr REST client, daemon readiness, and declarative resource upsert:
// thin fetch wrapper carrying X-Api-Key, monotonic auth-grace readiness loop,
// and schema-backed idempotent convergence shared by Prowlarr and *arr apps.

import { isDeepStrictEqual } from "node:util";

import { asRecords, isRecord } from "../ts-lib/guards.ts";
import { fetchJson, isAuthStatusError, pollUntil } from "../ts-lib/http.ts";
import { errorMessage, fromAsync, Result } from "../ts-lib/outcome.ts";
import { stripTrailingSlashes } from "../ts-lib/strings.ts";
import { ENABLE_FLAGS, patchRecord, stripMasked } from "./fields.ts";

export interface Client {
  preview?: boolean;
  req(
    method: string,
    path: string,
    payload?: unknown,
    timeoutSec?: number,
  ): Promise<unknown>;
}

export class ServarrClient implements Client {
  apiKey: string;
  base: string;
  preview = false;
  private syntheticId = 0;

  constructor(baseUrl: string, apiVersion: string, apiKey: string) {
    this.apiKey = apiKey;
    this.base = `${stripTrailingSlashes(baseUrl)}/api/${apiVersion}`;
  }

  async req(
    method: string,
    path: string,
    payload?: unknown,
    timeoutSec = 10,
  ): Promise<unknown> {
    if (method !== "GET" && this.preview) {
      console.log("preview", method, path.split("?", 1)[0]);
      this.syntheticId -= 1;
      return { ...(isRecord(payload) && payload), id: this.syntheticId };
    }

    const url = `${this.base}/${path.replace(/^\/+/, "")}`;

    return fetchJson(url, {
      headers: { "Content-Type": "application/json", "X-Api-Key": this.apiKey },
      method,
      payload,
      timeoutMs: timeoutSec * 1000,
    });
  }
}

export const implementationOf = (item: Record<string, unknown>): string =>
  String(item["implementation"] ?? "").toLowerCase();

const readyFailure = async (
  name: string,
  client: Client,
  authGrace: number,
): Promise<string | undefined> => {
  const probe = await fromAsync(() =>
    client.req("GET", "system/status", undefined, 3),
  );

  if (Result.isSuccess(probe)) return undefined;

  const message = errorMessage(probe.failure);

  // Servarr daemons reject keys for a while after SOPS rotation; only
  // a 401/403 surviving the grace period is fatal.
  if (isAuthStatusError(probe.failure) && performance.now() >= authGrace) {
    throw probe.failure;
  }

  return `${name}: ${message}`;
};

export const waitReady = async (
  clients: Record<string, Client>,
  deadlineSec = 180,
  authGraceSec = 30,
): Promise<void> => {
  const authGrace = performance.now() + authGraceSec * 1000;
  const pending = { ...clients };
  if (Object.keys(pending).length === 0) return;
  await pollUntil<undefined>(
    async () => {
      let reason = "";

      for (const [name, client] of Object.entries(pending)) {
        const failure = await readyFailure(name, client, authGrace);
        if (failure === undefined) delete pending[name];
        else reason = failure;
      }

      return Object.keys(pending).length === 0
        ? { done: true, value: undefined }
        : { done: false, reason };
    },
    {
      deadlineSec,
      intervalMs: 1000,
      get label() {
        return Object.keys(pending)
          .toSorted((a, b) => a.localeCompare(b))
          .join(", ");
      },
    },
  );
};

type MatchFunction = (item: Record<string, unknown>) => boolean;
type PatchFunction = (
  item: Record<string, unknown>,
  isCreating: boolean,
) => Record<string, unknown>;
type SchemaMatch = ((schema: Record<string, unknown>) => boolean) | string;

// Mutation count (0 or 1): 1 when a row was created or drifted, 0 otherwise
// (a forced put without drift writes but reports 0, like python's bool).
export const upsertRecord = async (
  client: Client,
  endpoint: string,
  current: Record<string, unknown> | undefined,
  schema: Record<string, unknown> | undefined,
  patchFunction: PatchFunction,
  isForcePut: boolean,
): Promise<number> => {
  if (current !== undefined) {
    const updated = patchFunction(structuredClone(current), false);

    const isDrifted = !isDeepStrictEqual(
      stripMasked(updated),
      stripMasked(current),
    );

    if (!isDrifted && !isForcePut) return 0;
    await client.req(
      "PUT",
      `${endpoint}/${String(current["id"])}?forceSave=true`,
      updated,
    );
    return isDrifted ? 1 : 0;
  }

  if (schema === undefined) return 0;
  const payload = patchFunction(structuredClone(schema), true);
  const disabled: Record<string, unknown> = {};

  for (const flag of ENABLE_FLAGS) {
    if (payload[flag] === true) disabled[flag] = false;
  }

  const created = await client.req("POST", `${endpoint}?forceSave=true`, {
    ...payload,
    ...disabled,
  });

  // CreateProvider runs live Test() when enabled even with forceSave=true;
  // UpdateProvider skips Test(), so create disabled then enable via PUT.
  if (
    Object.keys(disabled).length > 0 &&
    isRecord(created) &&
    Object.hasOwn(created, "id")
  ) {
    await client.req(
      "PUT",
      `${endpoint}/${String(created["id"])}?forceSave=true`,
      { ...payload, id: created["id"] },
    );
  }

  return 1;
};

export const upsert = async (
  client: Client,
  endpoint: string,
  doesMatch: MatchFunction,
  patchFunction: PatchFunction,
  schemaMatch: SchemaMatch | undefined,
  isForcePut: boolean,
): Promise<number> => {
  const current = asRecords(await client.req("GET", endpoint)).find((item) =>
    doesMatch(item),
  );

  if (current !== undefined || schemaMatch === undefined) {
    return await upsertRecord(
      client,
      endpoint,
      current,
      undefined,
      patchFunction,
      isForcePut,
    );
  }

  const predicate =
    typeof schemaMatch === "string"
      ? (schema: Record<string, unknown>) =>
          implementationOf(schema) === schemaMatch.toLowerCase()
      : schemaMatch;

  const schema = asRecords(await client.req("GET", `${endpoint}/schema`)).find(
    (entry) => predicate(entry),
  );

  if (schema === undefined) {
    throw new Error(`${endpoint} schema missing for ${String(schemaMatch)}`);
  }

  return await upsertRecord(
    client,
    endpoint,
    undefined,
    schema,
    patchFunction,
    isForcePut,
  );
};

// Idempotent singleton config convergence (e.g. config/mediamanagement):
// preserves unmanaged keys and returns 1 only when at least one desired key
// drifted.
export const reconcileSingleton = async (
  client: Client,
  endpoint: string,
  desired: Record<string, unknown>,
): Promise<number> => {
  if (Object.keys(desired).length === 0) return 0;
  const current = await client.req("GET", endpoint);

  if (!isRecord(current)) {
    throw new TypeError(`${endpoint} returned non-object payload`);
  }

  const { changed, next } = patchRecord(current, desired);
  if (!changed) return 0;
  const id = current["id"];

  const target =
    typeof id === "number" || typeof id === "string"
      ? `${endpoint}/${String(id)}`
      : endpoint;

  await client.req("PUT", target, next);
  return 1;
};
