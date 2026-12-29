import assert from "node:assert/strict";
import { test } from "node:test";

import { retryAfter } from "./execution.ts";

test("Retry-After accepts delta seconds and HTTP dates and never goes negative", () => {
  assert.equal(retryAfter(null), 0);
  assert.equal(retryAfter("2"), 2000);
  assert.equal(retryAfter("Thu, 01 Jan 1970 00:00:03 GMT", 1000), 2000);
  assert.equal(retryAfter("Thu, 01 Jan 1970 00:00:01 GMT", 5000), 0);
  assert.equal(retryAfter("soon"), 0);
});
