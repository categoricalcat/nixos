import assert from "node:assert/strict";
import { test } from "node:test";

import { parseRetryAfterMs } from "../ts-lib/http.ts";
import { httpError, readBody } from "./execution.ts";

test("response limits count UTF-8 bytes and cancel oversized streams", async () => {
  assert.equal(await readBody(new Response("é"), 2), "é");
  let isCancelled = false;

  const body = new ReadableStream<Uint8Array>({
    cancel() {
      isCancelled = true;
    },
    start(controller) {
      controller.enqueue(new Uint8Array(3));
    },
  });

  await assert.rejects(readBody(new Response(body), 2), /upstream_body_limit/);
  assert.equal(isCancelled, true);
  assert.equal(body.locked, false);
});

test("upstream errors preserve method, status and retry delay", () => {
  const response = new Response(null, {
    headers: { "Retry-After": "2" },
    status: 429,
  });

  const error = httpError(response, "limited", "POST");
  assert.equal(error.status, 429);
  assert.equal(error.method, "POST");
  assert.equal(error.retryAfterMs, 2000);
});

test("Retry-After accepts delta seconds and HTTP dates and never goes negative", () => {
  assert.equal(parseRetryAfterMs(null), 0);
  assert.equal(parseRetryAfterMs("2"), 2000);
  assert.equal(parseRetryAfterMs("Thu, 01 Jan 1970 00:00:03 GMT", 1000), 2000);
  assert.equal(parseRetryAfterMs("Thu, 01 Jan 1970 00:00:01 GMT", 5000), 0);
  assert.equal(parseRetryAfterMs("soon"), 0);
});
