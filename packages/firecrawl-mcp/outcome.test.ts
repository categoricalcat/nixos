import assert from "node:assert/strict";
import { test } from "node:test";

import {
  fail,
  flatMap,
  fromAsync,
  fromPromise,
  fromThrowable,
  map,
  ok,
  parseJson,
  type Result,
  withCleanup,
} from "./outcome.ts";
import { mulberry32 } from "./test-support.ts";

const SEED = 0x20_26_12_29;
const CASES = 200;

const randomResult = (random: () => number): Result<number, string> =>
  random() < 0.65
    ? ok(Math.floor((random() - 0.5) * 1000))
    : fail(`error-${Math.floor(random() * 100)}`);

const first = (value: number) => value * 3 + 1;
const second = (value: number) => `n:${value}`;

const half = (value: number): Result<number, string> =>
  value % 2 === 0 ? ok(value / 2) : fail("odd");

const reciprocal = (value: number): Result<string, string> =>
  value % 3 === 0 ? fail("div3") : ok(`1/${value}`);

test("property: Result satisfies Functor identity and composition laws", () => {
  const random = mulberry32(SEED);

  for (let index = 0; index < CASES; index += 1) {
    const sample = randomResult(random);
    const label = `case ${index} (seed ${SEED})`;
    assert.deepEqual(
      map(sample, (value) => value),
      sample,
      label,
    );
    assert.deepEqual(
      map(sample, (value) => second(first(value))),
      map(map(sample, first), second),
      label,
    );
  }
});

test("property: Result satisfies Monad left identity, right identity, and associativity", () => {
  const random = mulberry32(SEED + 1);

  for (let index = 0; index < CASES; index += 1) {
    const label = `case ${index} (seed ${SEED + 1})`;
    const value = Math.floor((random() - 0.5) * 100);
    assert.deepEqual(flatMap(ok(value), half), half(value), label);

    const sample = randomResult(random);
    assert.deepEqual(flatMap(sample, ok), sample, label);
    assert.deepEqual(
      flatMap(flatMap(sample, half), reciprocal),
      flatMap(sample, (number_) => flatMap(half(number_), reciprocal)),
      label,
    );
  }
});

test("property: parseJson round-trips JSON values and rejects malformed input", () => {
  const random = mulberry32(SEED + 2);

  for (let index = 0; index < CASES; index += 1) {
    const sample = {
      active: random() < 0.5,
      count: Math.floor(random() * 10_000),
      items: [index, null, `v-${Math.floor(random() * 100)}`],
    };

    const parsed = parseJson(JSON.stringify(sample));
    assert.deepEqual(parsed, ok(sample), `case ${index} (seed ${SEED + 2})`);
  }

  for (const malformed of ["", "{", "[1,]", "undefined"]) {
    assert.equal(parseJson(malformed).ok, false, malformed);
  }
});

test("fromPromise and fromAsync lift fulfillments, async rejections, and synchronous throws", async () => {
  assert.deepEqual(await fromPromise(Promise.resolve(42)), ok(42));

  for (const falsy of [undefined, null, "", false, 0]) {
    assert.deepEqual(await fromPromise(Promise.resolve(falsy)), ok(falsy));
    assert.deepEqual(fail(falsy), { error: falsy, ok: false });
  }

  const boom = new Error("boom");
  assert.deepEqual(await fromPromise(Promise.reject(boom)), fail(boom));
  assert.deepEqual(await fromAsync(() => "sync"), ok("sync"));
  assert.deepEqual(
    await fromAsync(() => {
      throw boom;
    }),
    fail(boom),
  );
  assert.deepEqual(
    await fromAsync(async () => {
      throw boom;
    }),
    fail(boom),
  );
  assert.deepEqual(
    fromThrowable(() => {
      throw boom;
    }),
    fail(boom),
  );
});

test("withCleanup always runs cleanup and preserves the original outcome", async () => {
  const events: string[] = [];

  const value = await withCleanup(
    async () => {
      events.push("run-ok");
      return "done";
    },
    async () => {
      await Promise.resolve();
      events.push("cleanup-ok");
    },
  );

  assert.equal(value, "done");
  const boom = new Error("failed");

  const failed = await fromPromise(
    withCleanup(
      async () => {
        events.push("run-fail");
        throw boom;
      },
      () => {
        events.push("cleanup-fail");
      },
    ),
  );

  assert.deepEqual(failed, fail(boom));
  const cleanupError = new Error("cleanup-boom");

  const cleanupFailed = await fromPromise(
    withCleanup(
      async () => "ok",
      async () => {
        await Promise.resolve();
        throw cleanupError;
      },
    ),
  );

  assert.deepEqual(cleanupFailed, fail(cleanupError));
  assert.deepEqual(events, [
    "run-ok",
    "cleanup-ok",
    "run-fail",
    "cleanup-fail",
  ]);
});
