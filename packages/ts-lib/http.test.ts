/* eslint-disable sonarjs/no-clear-text-protocols -- HTTP fixture URLs for unit testing fetchJson */

import assert from "node:assert/strict";
import { after, before, describe, it } from "node:test";

import {
  fetchJson,
  HttpError,
  isAuthStatusError,
  mediaBrowserAuthHeader,
  parseRetryAfterMs,
  pollUntil,
} from "./http.ts";
import { withCleanup } from "./outcome.ts";

const seenDefaultRequests: [string, RequestInit | undefined][] = [];

const empty204Handler = (url: string, init?: RequestInit): Response => {
  seenDefaultRequests.push([url, init]);
  return new Response(null, { status: 204 });
};

describe("http helpers, retry-after parsing, and polling", () => {
  const realFetch = globalThis.fetch;

  let nextHandler: (url: string, init?: RequestInit) => Response =
    empty204Handler;

  before(() => {
    Object.defineProperty(globalThis, "fetch", {
      configurable: true,
      value: (input: string | URL, init?: RequestInit) =>
        Promise.resolve(nextHandler(String(input), init)),
      writable: true,
    });
  });

  after(() => {
    Object.defineProperty(globalThis, "fetch", {
      configurable: true,
      value: realFetch,
      writable: true,
    });
  });

  it("parses numeric and HTTP-date Retry-After headers", () => {
    const now = Date.UTC(2026, 0, 1, 0, 0, 0);
    assert.equal(parseRetryAfterMs(null, now), 0);
    assert.equal(parseRetryAfterMs(" 2.5 ", now), 2500);
    assert.equal(parseRetryAfterMs("-3", now), 0);
    assert.equal(parseRetryAfterMs("Thu, 01 Jan 2026 00:00:05 GMT", now), 5000);
    assert.equal(parseRetryAfterMs("Thu, 01 Jan 2026 00:00:00 GMT", now), 0);
    assert.equal(parseRetryAfterMs("garbage", now), 0);
  });

  it("classifies 401/403 HttpError and legacy HTTP auth errors", () => {
    assert.equal(
      isAuthStatusError(new HttpError("GET", "http://x", 401, "unauth")),
      true,
    );
    assert.equal(
      isAuthStatusError(new HttpError("GET", "http://x", 403, "forbidden")),
      true,
    );
    assert.equal(
      isAuthStatusError(new HttpError("GET", "http://x", 500, "err")),
      false,
    );
    assert.equal(
      isAuthStatusError(new Error("GET http://x -> HTTP 401: denied")),
      true,
    );
  });

  it("handles JSON payloads, empty bodies, tolerated statuses, and error metadata in fetchJson", async () => {
    assert.equal(await fetchJson("http://example.invalid/initial"), undefined);
    assert.equal(
      seenDefaultRequests.at(-1)?.[0],
      "http://example.invalid/initial",
    );

    let seenHeaders: RequestInit["headers"];

    nextHandler = (_url, init) => {
      seenHeaders = init?.headers;
      return new Response(null, { status: 204 });
    };

    assert.equal(await fetchJson("http://example.invalid/empty"), undefined);
    assert.deepEqual(seenHeaders, {});

    nextHandler = (_url, init) => {
      seenHeaders = init?.headers;
      return Response.json({ ok: true }, { status: 200 });
    };

    const reply = await fetchJson("http://example.invalid/post", {
      method: "POST",
      payload: { x: 1 },
    });

    assert.deepEqual(reply, { ok: true });
    assert.deepEqual(seenHeaders, { "Content-Type": "application/json" });

    nextHandler = () => new Response("missing", { status: 404 });

    assert.equal(
      await fetchJson("http://example.invalid/item", {
        method: "DELETE",
        tolerateStatuses: [404],
      }),
      undefined,
    );

    nextHandler = () =>
      new Response("slow down", {
        headers: { "retry-after": "3" },
        status: 429,
      });

    await assert.rejects(
      () => fetchJson("http://example.invalid/busy"),
      (error: unknown) =>
        error instanceof HttpError &&
        error.status === 429 &&
        error.retryAfterMs === 3000,
    );

    nextHandler = () => new Response("{not-json", { status: 200 });
    await assert.rejects(
      () => fetchJson("http://example.invalid/bad"),
      /invalid JSON response/,
    );
  });

  it("polls until done, respects timeouts, and supports AbortSignal cancellation", async () => {
    let attempts = 0;

    const ok = await pollUntil(
      async () => {
        attempts += 1;
        return attempts >= 2
          ? { done: true, value: "ready" }
          : { done: false, reason: "starting" };
      },
      { deadlineSec: 2, intervalMs: 1, label: "service" },
    );

    assert.equal(ok, "ready");
    assert.equal(attempts, 2);

    await assert.rejects(
      () =>
        pollUntil(async () => ({ done: false, reason: "never" }), {
          deadlineSec: 0.01,
          intervalMs: 5,
          label: "never-service",
        }),
      /timed out waiting for never-service: never/,
    );

    const controller = new AbortController();

    await withCleanup(
      () => {
        controller.abort();
        return assert.rejects(() =>
          pollUntil(async () => ({ done: false, reason: "wait" }), {
            deadlineSec: 5,
            intervalMs: 1000,
            label: "aborted",
            signal: controller.signal,
          }),
        );
      },
      () => {
        controller.abort();
      },
    );
  });

  it("formats MediaBrowser authorization headers with and without token", () => {
    assert.equal(
      mediaBrowserAuthHeader("jellyfin-reconcile", "jellyfin-reconcile"),
      'MediaBrowser Client="jellyfin-reconcile", Device="nixos", DeviceId="jellyfin-reconcile", Version="1.0.0"',
    );
    assert.equal(
      mediaBrowserAuthHeader("digarr-reconcile", "digarr-reconcile", "tok"),
      'MediaBrowser Client="digarr-reconcile", Device="nixos", DeviceId="digarr-reconcile", Version="1.0.0", Token="tok"',
    );
  });
});
