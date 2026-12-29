import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mock, test } from "node:test";
import { setTimeout as delay } from "node:timers/promises";

import { withCleanup } from "../ts-lib/outcome.ts";
import { control, disconnect, submit } from "./jobs.ts";
import {
  callTool,
  expectToolError,
  jsonResponse,
  mockState,
  toolText,
} from "./test-support.ts";

test("fifty waiters coalesce, cancellation and polling do not restart work", async () => {
  mockState.fetchCount = 0;

  mockState.handler = async () => {
    await delay(50);
    return jsonResponse(
      JSON.stringify({ data: { markdown: "done" }, success: true }),
    );
  };

  const ids = await Promise.all(
    Array.from({ length: 50 }, async () => {
      const result = await callTool("scrape", {
        async: true,
        url: "https://example.org/slow",
      });

      return String(JSON.parse(toolText(result)).jobId);
    }),
  );

  assert.equal(new Set(ids).size, 50);

  const poll = async (action: string, index: number) =>
    toolText(await callTool("job", { action, jobId: ids[index] }));

  await poll("cancel", 0);
  assert.equal(JSON.parse(await poll("cancel", 0)).state, "cancelled");

  for (let index = 0; index < 50; index++) {
    if (JSON.parse(await poll("status", 1)).state === "succeeded") break;
    await delay(100);
  }

  assert.equal(await poll("result", 1), "done");
  assert.equal(await poll("result", 1), "done");
  assert.equal(mockState.fetchCount, 1);
  await expectToolError(
    "job",
    { action: "status", jobId: "bad" },
    /invalid_job_id/,
  );
});

test("detached jobs enforce 1 MiB result cap, retention expiry, disconnect cleanup, admission cap, and poll limit", async () => {
  await withCleanup(
    async () => {
      mock.timers.enable({ apis: ["setTimeout"] });

      const oversized = JSON.parse(
        await submit("scrape", { url: "https://example.org/huge" }, true, () =>
          Promise.resolve("x".repeat(1_048_577)),
        ),
      ) as { jobId: string };

      for (let tick = 0; tick < 25; tick++) await Promise.resolve();
      assert.throws(
        () => control({ action: "result", jobId: oversized.jobId }),
        /result_too_large/,
      );

      const expiring = JSON.parse(
        await submit(
          "scrape",
          { url: "https://example.org/expire" },
          true,
          () => Promise.resolve("ephemeral"),
        ),
      ) as { jobId: string };

      for (let tick = 0; tick < 25; tick++) await Promise.resolve();
      assert.equal(
        control({ action: "result", jobId: expiring.jobId }),
        "ephemeral",
      );
      mock.timers.tick(300_000);
      assert.throws(
        () => control({ action: "status", jobId: expiring.jobId }),
        /unknown_or_expired_job/,
      );
    },
    () => {
      mock.timers.reset();
      disconnect();
    },
  );

  const gate = Promise.withResolvers<void>();

  await withCleanup(
    async () => {
      const ids: string[] = [];

      for (let index = 0; index < 128; index++) {
        const created = JSON.parse(
          await submit(
            "scrape",
            { maxAge: 0, url: `https://example.org/job-${index}` },
            true,
            async () => {
              await gate.promise;
              return "ok";
            },
          ),
        ) as { jobId: string };

        ids.push(created.jobId);
      }

      await assert.rejects(
        submit("scrape", { url: "https://example.org/overflow" }, true, () =>
          Promise.resolve("x"),
        ),
        /admission_full/,
      );

      const firstId = ids[0] ?? randomUUID();
      disconnect();
      assert.throws(
        () => control({ action: "status", jobId: firstId }),
        /unknown_or_expired_job/,
      );
    },
    () => {
      gate.resolve();
      disconnect();
    },
  );

  const polled = JSON.parse(
    await submit("scrape", { url: "https://example.org/poll" }, true, () =>
      Promise.resolve("done"),
    ),
  ) as { jobId: string };

  assert.throws(() => {
    for (let index = 0; index <= 130; index++) {
      control({ action: "status", jobId: polled.jobId });
    }
  }, /poll_limit/);
  disconnect();
});
