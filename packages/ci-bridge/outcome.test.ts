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

const formatResult = (result: Result<number, string>): string =>
  result.ok ? `ok:${String(result.value)}` : `error:${result.error}`;

test("ok and fail construct discriminated Result values", () => {
  const success = ok(42);
  const failure = fail("bad input");

  assert.deepEqual(success, { ok: true, value: 42 });
  assert.deepEqual(failure, { error: "bad input", ok: false });
  assert.equal(formatResult(success), "ok:42");
  assert.equal(formatResult(failure), "error:bad input");
  assert.deepEqual(ok(null), { ok: true, value: null });
  assert.deepEqual(fail(null), { error: null, ok: false });
});

test("fromPromise captures resolved values and rejected errors", async () => {
  const resolved = await fromPromise(Promise.resolve("ready"));
  assert.deepEqual(resolved, { ok: true, value: "ready" });

  const boom = new Error("promise rejected");
  const rejected = await fromPromise(Promise.reject(boom));
  assert.ok(!rejected.ok);
  assert.equal(rejected.error, boom);
});

test("fromAsync captures sync values, async values, sync throws, and rejections", async () => {
  const syncValue = await fromAsync(() => 7);
  assert.deepEqual(syncValue, { ok: true, value: 7 });

  const asyncValue = await fromAsync(() => Promise.resolve("async-ok"));
  assert.deepEqual(asyncValue, { ok: true, value: "async-ok" });

  const syncBoom = new Error("sync throw");

  const syncFailed = await fromAsync(() => {
    throw syncBoom;
  });

  assert.ok(!syncFailed.ok);
  assert.equal(syncFailed.error, syncBoom);

  const asyncBoom = new Error("async reject");

  const asyncFailed = await fromAsync(async () => {
    await Promise.resolve();
    throw asyncBoom;
  });

  assert.ok(!asyncFailed.ok);
  assert.equal(asyncFailed.error, asyncBoom);
});

test("fromThrowable captures synchronous return values and thrown errors", () => {
  const parsed = fromThrowable((): unknown => JSON.parse('{"count":2}'));
  assert.deepEqual(parsed, { ok: true, value: { count: 2 } });

  const malformed = fromThrowable((): unknown => JSON.parse("{broken"));
  assert.ok(!malformed.ok);
  assert.ok(malformed.error instanceof SyntaxError);

  const boom = new TypeError("bad argument");

  const failed = fromThrowable(() => {
    throw boom;
  });

  assert.ok(!failed.ok);
  assert.equal(failed.error, boom);
});

test("withSyncCleanup always runs cleanup and preserves return value or error", () => {
  const steps: string[] = [];

  const value = withSyncCleanup(
    () => {
      steps.push("run");
      return 99;
    },
    () => {
      steps.push("cleanup");
    },
  );

  assert.equal(value, 99);
  assert.deepEqual(steps, ["run", "cleanup"]);

  const failureSteps: string[] = [];
  const boom = new Error("sync failure");

  const runFailing = (): never => {
    failureSteps.push("run");
    throw boom;
  };

  const recordCleanup = (): void => {
    failureSteps.push("cleanup");
  };

  assert.throws(
    () => withSyncCleanup(runFailing, recordCleanup),
    (error: unknown) => error === boom,
  );
  assert.deepEqual(failureSteps, ["run", "cleanup"]);

  const cleanupBoom = new Error("cleanup failure");

  const throwCleanup = (): void => {
    throw cleanupBoom;
  };

  assert.throws(
    () => withSyncCleanup(runFailing, throwCleanup),
    (error: unknown) => error === cleanupBoom,
  );
});

test("withCleanup awaits cleanup on resolution, rejection, and sync throws", async () => {
  const steps: string[] = [];

  const value = await withCleanup(
    async () => {
      steps.push("run");
      await Promise.resolve();
      return "done";
    },
    async () => {
      await Promise.resolve();
      steps.push("cleanup");
    },
  );

  assert.equal(value, "done");
  assert.deepEqual(steps, ["run", "cleanup"]);

  const rejectSteps: string[] = [];
  const asyncBoom = new Error("async failure");

  await assert.rejects(
    withCleanup(
      async () => {
        rejectSteps.push("run");
        await Promise.resolve();
        throw asyncBoom;
      },
      () => {
        rejectSteps.push("cleanup");
      },
    ),
    (error: unknown) => error === asyncBoom,
  );
  assert.deepEqual(rejectSteps, ["run", "cleanup"]);

  const syncSteps: string[] = [];
  const syncBoom = new Error("sync start failure");

  await assert.rejects(
    withCleanup(
      () => {
        syncSteps.push("run");
        throw syncBoom;
      },
      async () => {
        await Promise.resolve();
        syncSteps.push("cleanup");
      },
    ),
    (error: unknown) => error === syncBoom,
  );
  assert.deepEqual(syncSteps, ["run", "cleanup"]);
});
