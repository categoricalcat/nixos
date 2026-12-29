import assert from "node:assert/strict";
import test from "node:test";

import {
  errorMessage,
  fail,
  fromAsync,
  fromPromise,
  fromThrowable,
  ok,
  type Result,
  withCleanup,
  withSyncCleanup,
} from "./outcome.ts";

test("ok and fail construct discriminated Result values", () => {
  const success: Result<number, string> = ok(42);
  const failure: Result<number, string> = fail("boom");

  assert.deepEqual(success, { ok: true, value: 42 });
  assert.deepEqual(failure, { error: "boom", ok: false });
});

test("errorMessage extracts Error.message and stringifies non-Error values", () => {
  assert.equal(errorMessage(new Error("request failed")), "request failed");
  assert.equal(errorMessage("plain text"), "plain text");
  assert.equal(errorMessage(404), "404");
  assert.equal(errorMessage(null), "null");
});

test("fromPromise wraps fulfilled and rejected promises", async () => {
  const fulfilled = await fromPromise(Promise.resolve("healthy"));
  assert.deepEqual(fulfilled, { ok: true, value: "healthy" });

  const cause = new Error("connection refused");
  const rejected = await fromPromise(Promise.reject(cause));
  assert.equal(rejected.ok, false);
  if (!rejected.ok) assert.equal(rejected.error, cause);
});

test("fromAsync captures sync returns, async fulfillments, sync throws, and rejections", async () => {
  const syncValue = await fromAsync(() => 7);
  assert.deepEqual(syncValue, { ok: true, value: 7 });

  const asyncValue = await fromAsync(async () => "ready");
  assert.deepEqual(asyncValue, { ok: true, value: "ready" });

  const syncError = new Error("sync boom");

  const syncFailure = await fromAsync(() => {
    throw syncError;
  });

  assert.equal(syncFailure.ok, false);
  if (!syncFailure.ok) assert.equal(syncFailure.error, syncError);

  const asyncError = new Error("async boom");

  const asyncFailure = await fromAsync(async () => {
    throw asyncError;
  });

  assert.equal(asyncFailure.ok, false);
  if (!asyncFailure.ok) assert.equal(asyncFailure.error, asyncError);
});

test("fromThrowable captures synchronous return values and thrown errors", () => {
  const value = fromThrowable(() => JSON.parse('{"a":1}') as { a: number });
  assert.deepEqual(value, { ok: true, value: { a: 1 } });

  const boom = new Error("missing file");

  const errorFailure = fromThrowable(() => {
    throw boom;
  });

  assert.equal(errorFailure.ok, false);
  if (!errorFailure.ok) assert.equal(errorFailure.error, boom);

  const rawFailure = fromThrowable(() => {
    const reason: unknown = "non-error";
    throw reason;
  });

  assert.deepEqual(rawFailure, { error: "non-error", ok: false });
});

test("withSyncCleanup runs cleanup on return and on throw", () => {
  const events: string[] = [];

  const value = withSyncCleanup(
    () => {
      events.push("run");
      return "done";
    },
    () => {
      events.push("cleanup");
    },
  );

  assert.equal(value, "done");
  assert.deepEqual(events, ["run", "cleanup"]);

  const boom = new Error("sync cleanup failure");
  let didCleanup = false;

  assert.throws(
    () =>
      withSyncCleanup(
        () => {
          throw boom;
        },
        () => {
          didCleanup = true;
        },
      ),
    (caught) => caught === boom,
  );
  assert.equal(didCleanup, true);
});

test("withCleanup runs cleanup on fulfillment, rejection, and sync throw", async () => {
  const events: string[] = [];

  const value = await withCleanup(
    async () => {
      events.push("run");
      return "done";
    },
    async () => {
      events.push("cleanup");
    },
  );

  assert.equal(value, "done");
  assert.deepEqual(events, ["run", "cleanup"]);

  const asyncBoom = new Error("async cleanup failure");
  let didAsyncCleanup = false;

  await assert.rejects(
    withCleanup(
      async () => {
        throw asyncBoom;
      },
      async () => {
        didAsyncCleanup = true;
      },
    ),
    (caught) => caught === asyncBoom,
  );
  assert.equal(didAsyncCleanup, true);

  const syncBoom = new Error("sync throw in withCleanup");
  let didSyncCleanup = false;

  await assert.rejects(
    withCleanup(
      () => {
        throw syncBoom;
      },
      () => {
        didSyncCleanup = true;
      },
    ),
    (caught) => caught === syncBoom,
  );
  assert.equal(didSyncCleanup, true);
});
