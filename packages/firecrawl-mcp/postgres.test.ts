import assert from "node:assert/strict";
import { test } from "node:test";

import { fromPromise, Result, withCleanup } from "../ts-lib/outcome.ts";
import { transaction } from "./postgres.ts";
import "./test-support.ts";

test("a cancelled transaction never runs and does not stall its successor", async () => {
  const order: string[] = [];

  const stalled = (async () => {
    await transaction("SELECT pg_sleep(1);");
    order.push("stalled");
  })();

  const cancelled = (async () => {
    const outcome = await fromPromise(
      transaction(
        "INSERT INTO pacing VALUES ('cancelled', now());",
        AbortSignal.timeout(100),
      ),
    );

    if (Result.isFailure(outcome)) order.push("cancelled");
    return outcome;
  })();

  await withCleanup(
    async () => {
      assert.equal(
        await transaction(
          "SELECT count(*) FROM pacing WHERE backend='cancelled';",
        ),
        "0",
      );
      await stalled;
      const outcome = await cancelled;
      assert.equal(Result.isSuccess(outcome), false);

      if (Result.isFailure(outcome)) {
        assert.ok(
          outcome.failure instanceof DOMException &&
            outcome.failure.name === "TimeoutError",
          String(outcome.failure),
        );
      }

      assert.deepEqual(order, ["cancelled", "stalled"]);
    },
    async () => {
      await transaction("DELETE FROM pacing WHERE backend='cancelled';");
    },
  );
});
