import assert from "node:assert/strict";
import { test } from "node:test";

import {
  fail,
  fromAsync,
  fromPromise,
  fromThrowable,
  ok,
  withCleanup,
  withSyncCleanup,
} from "./outcome.ts";

test("ok and fail construct discriminated Result values", () => {
  assert.deepEqual(ok(42), { ok: true, value: 42 });
  assert.deepEqual(fail("boom"), { error: "boom", ok: false });
});

test("fromThrowable captures returned values and thrown errors", () => {
  assert.deepEqual(
    fromThrowable(() => JSON.parse('{"count":1}') as unknown),
    { ok: true, value: { count: 1 } },
  );

  const boom = new Error("sync failure");

  const outcome = fromThrowable(() => {
    throw boom;
  });

  if (outcome.ok) {
    assert.fail("expected sync failure");
  }

  assert.equal(outcome.error, boom);
});

test("fromPromise lifts fulfilled and rejected promises", async () => {
  assert.deepEqual(await fromPromise(Promise.resolve("done")), {
    ok: true,
    value: "done",
  });

  const boom = new Error("rejected promise");
  const outcome = await fromPromise(Promise.reject(boom));

  if (outcome.ok) {
    assert.fail("expected rejected promise");
  }

  assert.equal(outcome.error, boom);
});

test("fromAsync lifts sync values, promises, sync throws, and rejections", async () => {
  assert.deepEqual(await fromAsync(() => 7), { ok: true, value: 7 });
  assert.deepEqual(await fromAsync(() => Promise.resolve(9)), {
    ok: true,
    value: 9,
  });

  const syncBoom = new Error("sync throw");

  const syncOutcome = await fromAsync(() => {
    throw syncBoom;
  });

  if (syncOutcome.ok) {
    assert.fail("expected sync throw");
  }

  assert.equal(syncOutcome.error, syncBoom);

  const asyncBoom = new Error("async rejection");
  const asyncOutcome = await fromAsync(() => Promise.reject(asyncBoom));

  if (asyncOutcome.ok) {
    assert.fail("expected async rejection");
  }

  assert.equal(asyncOutcome.error, asyncBoom);
});

test("withCleanup and withSyncCleanup always run cleanup and preserve outcomes", async () => {
  const events: string[] = [];

  assert.equal(
    withSyncCleanup(
      () => {
        events.push("sync-ok");
        return 1;
      },
      () => {
        events.push("sync-clean");
      },
    ),
    1,
  );

  const boom = new Error("boom");

  assert.deepEqual(
    fromThrowable(() =>
      withSyncCleanup(
        () => {
          events.push("sync-fail");
          throw boom;
        },
        () => {
          events.push("sync-fail-clean");
        },
      ),
    ),
    fail(boom),
  );

  assert.equal(
    await withCleanup(
      async () => {
        events.push("async-ok");
        return 2;
      },
      () => {
        events.push("async-clean");
      },
    ),
    2,
  );

  assert.deepEqual(
    await fromPromise(
      withCleanup(
        async () => {
          events.push("async-fail");
          throw boom;
        },
        () => {
          events.push("async-fail-clean");
        },
      ),
    ),
    fail(boom),
  );

  assert.deepEqual(events, [
    "sync-ok",
    "sync-clean",
    "sync-fail",
    "sync-fail-clean",
    "async-ok",
    "async-clean",
    "async-fail",
    "async-fail-clean",
  ]);
});
