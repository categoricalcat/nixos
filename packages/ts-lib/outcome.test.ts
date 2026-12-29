import assert from "node:assert/strict";
import { describe, it } from "node:test";

import {
  errorMessage,
  fromAsync,
  fromPromise,
  fromThrowable,
  parseJson,
  pipe,
  Result,
  withCleanup,
  withSyncCleanup,
} from "./outcome.ts";
import { mulberry32 } from "./test-support.ts";

const SAMPLES = 200;

const sampleResult = (random: () => number): Result.Result<number, string> => {
  return random() < 0.35
    ? Result.fail(`err-${Math.floor(random() * 100)}`)
    : Result.succeed(Math.floor(random() * 1000) - 500);
};

const addSeed = (n: number) => n + 17;
const doubleValue = (n: number) => n * 2;
const identityValue = <T>(value: T): T => value;

const halfIfEven = (n: number): Result.Result<number, string> =>
  n % 2 === 0 ? Result.succeed(n / 2) : Result.fail("odd");

const shiftIfSmall = (n: number): Result.Result<number, string> =>
  Math.abs(n) < 400 ? Result.succeed(n + 5) : Result.fail("too-large");

const throwingOrReturning = (n: number): number => {
  if (n % 3 === 0) throw new Error(`boom-${n}`);
  return n * 3;
};

const rejectingOrResolving = async (n: number): Promise<number> => {
  await Promise.resolve();
  if (n % 3 === 0) throw new Error(`async-boom-${n}`);
  return n + 1;
};

describe("outcome Result and boundary combinators", () => {
  it("satisfies Functor and Monad laws across 200 seeded cases", () => {
    const random = mulberry32(20_261_228);

    for (let index = 0; index < SAMPLES; index += 1) {
      const value = Math.floor(random() * 1000) - 500;
      const result = sampleResult(random);

      assert.deepEqual(
        pipe(
          result,
          Result.map((n) => identityValue(n)),
        ),
        result,
      );
      assert.deepEqual(
        pipe(
          result,
          Result.map((n) => addSeed(n)),
          Result.map((n) => doubleValue(n)),
        ),
        pipe(
          result,
          Result.map((n) => doubleValue(addSeed(n))),
        ),
      );

      assert.deepEqual(
        pipe(
          Result.succeed(value),
          Result.flatMap((n) => halfIfEven(n)),
        ),
        halfIfEven(value),
      );
      assert.deepEqual(
        pipe(
          result,
          Result.flatMap((n) => Result.succeed(n)),
        ),
        result,
      );
      assert.deepEqual(
        pipe(
          result,
          Result.flatMap((n) => halfIfEven(n)),
          Result.flatMap((n) => shiftIfSmall(n)),
        ),
        pipe(
          result,
          Result.flatMap((n) =>
            pipe(
              halfIfEven(n),
              Result.flatMap((m) => shiftIfSmall(m)),
            ),
          ),
        ),
      );

      const wrapped = fromThrowable(() => throwingOrReturning(value));

      if (value % 3 === 0) {
        assert.equal(Result.isFailure(wrapped), true);
      } else {
        assert.deepEqual(wrapped, Result.succeed(value * 3));
      }
    }
  });

  it("lifts sync throws, async rejections, and falsy values via fromPromise and fromAsync", async () => {
    const falsyValues = [undefined, null, false, 0, "", NaN] as const;

    for (const value of falsyValues) {
      const resolved = await fromPromise(Promise.resolve(value));
      assert.equal(Result.isSuccess(resolved), true);

      if (Result.isSuccess(resolved)) {
        assert.equal(Object.is(resolved.success, value), true);
      }

      const syncOutcome = await fromAsync(() => value);
      assert.equal(Result.isSuccess(syncOutcome), true);

      if (Result.isSuccess(syncOutcome)) {
        assert.equal(Object.is(syncOutcome.success, value), true);
      }
    }

    const rejected = await fromPromise(Promise.reject(new Error("rejected")));
    assert.equal(Result.isFailure(rejected), true);

    if (Result.isFailure(rejected)) {
      assert.equal(errorMessage(rejected.failure), "rejected");
    }

    const syncThrow = await fromAsync(() => {
      throw new Error("sync-throw");
    });

    assert.equal(Result.isFailure(syncThrow), true);

    const asyncOutcome = await fromAsync(() => rejectingOrResolving(4));
    assert.deepEqual(asyncOutcome, Result.succeed(5));

    const asyncFail = await fromAsync(() => rejectingOrResolving(6));
    assert.equal(Result.isFailure(asyncFail), true);
  });

  it("runs cleanup unconditionally in withSyncCleanup and withCleanup", async () => {
    let syncCleaned = 0;

    const syncValue = withSyncCleanup(
      () => 0,
      () => {
        syncCleaned += 1;
      },
    );

    assert.equal(syncValue, 0);
    assert.equal(syncCleaned, 1);

    assert.throws(
      () =>
        withSyncCleanup(
          () => {
            throw new Error("sync-fail");
          },
          () => {
            syncCleaned += 1;
          },
        ),
      /sync-fail/,
    );
    assert.equal(syncCleaned, 2);

    let asyncCleaned = 0;

    const asyncValue = await withCleanup(
      () => "sync-in-async",
      async () => {
        await Promise.resolve();
        asyncCleaned += 1;
      },
    );

    assert.equal(asyncValue, "sync-in-async");
    assert.equal(asyncCleaned, 1);

    await assert.rejects(
      () =>
        withCleanup(
          async () => {
            await Promise.resolve();
            throw new Error("async-fail");
          },
          () => {
            asyncCleaned += 1;
          },
        ),
      /async-fail/,
    );
    assert.equal(asyncCleaned, 2);

    await assert.rejects(
      () =>
        withCleanup(
          async () => "ok",
          () => {
            throw new Error("cleanup-boom");
          },
        ),
      /cleanup-boom/,
    );
  });

  it("parses JSON values and formats error messages cleanly", () => {
    assert.deepEqual(parseJson('{"a":1}'), Result.succeed({ a: 1 }));
    assert.deepEqual(parseJson("null"), Result.succeed(null));
    assert.deepEqual(parseJson("false"), Result.succeed(false));
    assert.equal(Result.isFailure(parseJson("{bad")), true);
    assert.equal(errorMessage(new Error("msg")), "msg");
    assert.equal(errorMessage(42), "42");
  });
});
