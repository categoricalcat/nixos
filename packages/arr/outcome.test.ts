import assert from "node:assert/strict";
import { test } from "node:test";

import {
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
  assert.deepEqual(success, { ok: true, value: 42 });
  assert.equal(success.ok, true);
  assert.equal(success.value, 42);

  const nullSuccess = ok(null);
  assert.deepEqual(nullSuccess, { ok: true, value: null });

  const boom = new Error("failure");
  const failure: Result<number, Error> = fail(boom);
  assert.deepEqual(failure, { error: boom, ok: false });
  assert.equal(failure.ok, false);
  assert.equal(failure.error, boom);
});

test("fromPromise lifts fulfilled and rejected promises without throwing", async () => {
  const fulfilled = await fromPromise(Promise.resolve("ready"));
  assert.deepEqual(fulfilled, { ok: true, value: "ready" });

  const boom = new Error("rejected");
  const rejected = await fromPromise(Promise.reject(boom));
  assert.equal(rejected.ok, false);
  assert.equal(rejected.error, boom);

  const nonError: unknown = { code: "ECONNREFUSED" };
  const plainRejected = await fromPromise(Promise.reject(nonError));
  assert.equal(plainRejected.ok, false);
  assert.equal(plainRejected.error, nonError);
});

test("fromAsync lifts sync returns, async resolves, sync throws, and async rejections", async () => {
  const syncValue = await fromAsync(() => 7);
  assert.deepEqual(syncValue, { ok: true, value: 7 });

  const asyncValue = await fromAsync(() => Promise.resolve("async-ok"));
  assert.deepEqual(asyncValue, { ok: true, value: "async-ok" });

  const empty = await fromAsync(async () => {
    await Promise.resolve();
  });

  assert.equal(empty.ok, true);
  assert.equal(empty.value, undefined);

  const syncBoom = new Error("sync-throw");

  const syncFailed = await fromAsync(() => {
    throw syncBoom;
  });

  assert.equal(syncFailed.ok, false);
  assert.equal(syncFailed.error, syncBoom);

  const asyncBoom = new Error("async-reject");

  const asyncFailed = await fromAsync(async () => {
    await Promise.resolve();
    throw asyncBoom;
  });

  assert.equal(asyncFailed.ok, false);
  assert.equal(asyncFailed.error, asyncBoom);
});

test("fromThrowable lifts synchronous returns and thrown values", () => {
  const parsed = fromThrowable(() => JSON.parse('{"count":3}') as unknown);
  assert.deepEqual(parsed, { ok: true, value: { count: 3 } });

  const boom = new Error("sync-boom");

  const failed = fromThrowable(() => {
    throw boom;
  });

  assert.equal(failed.ok, false);
  assert.equal(failed.error, boom);

  const nonError: unknown = { code: "ENOENT" };

  const plainFailed = fromThrowable(() => {
    throw nonError;
  });

  assert.equal(plainFailed.ok, false);
  assert.equal(plainFailed.error, nonError);
});

test("withSyncCleanup runs cleanup after both return and throw", () => {
  const events: string[] = [];

  const value = withSyncCleanup(
    () => {
      events.push("run");
      return 99;
    },
    () => {
      events.push("cleanup");
    },
  );

  assert.equal(value, 99);
  assert.deepEqual(events, ["run", "cleanup"]);

  const boom = new Error("sync-cleanup-error");
  let isCleaned = false;

  assert.throws(
    () =>
      withSyncCleanup(
        () => {
          throw boom;
        },
        () => {
          isCleaned = true;
        },
      ),
    (error: unknown) => error === boom,
  );

  assert.equal(isCleaned, true);

  const cleanupError = new Error("cleanup-failed");

  assert.throws(
    () =>
      withSyncCleanup(
        () => "ok",
        () => {
          throw cleanupError;
        },
      ),
    (error: unknown) => error === cleanupError,
  );
});

test("withCleanup awaits cleanup after resolve, rejection, and sync throw", async () => {
  const events: string[] = [];

  const value = await withCleanup(
    async () => {
      await Promise.resolve();
      events.push("run");
      return "done";
    },
    async () => {
      events.push("cleanup-start");
      await Promise.resolve();
      events.push("cleanup-end");
    },
  );

  assert.equal(value, "done");
  assert.deepEqual(events, ["run", "cleanup-start", "cleanup-end"]);

  const asyncBoom = new Error("async-cleanup-reject");
  let isRejectCleaned = false;

  await assert.rejects(
    withCleanup(
      async () => {
        await Promise.resolve();
        throw asyncBoom;
      },
      () => {
        isRejectCleaned = true;
      },
    ),
    (error: unknown) => error === asyncBoom,
  );

  assert.equal(isRejectCleaned, true);

  const syncBoom = new Error("sync-cleanup-reject");
  let isSyncThrowCleaned = false;

  await assert.rejects(
    withCleanup(
      () => {
        throw syncBoom;
      },
      async () => {
        await Promise.resolve();
        isSyncThrowCleaned = true;
      },
    ),
    (error: unknown) => error === syncBoom,
  );

  assert.equal(isSyncThrowCleaned, true);
});
