import assert from "node:assert/strict";
import { test } from "node:test";
import { setTimeout as delay } from "node:timers/promises";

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
