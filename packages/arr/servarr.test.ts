import assert from "node:assert/strict";
import { test } from "node:test";

import { type Client, ServarrClient, waitReady } from "./servarr.ts";

class AuthFlakyClient implements Client {
  fails: number;

  constructor(fails: number) {
    this.fails = fails;
  }

  async req(method: string, requestPath: string): Promise<unknown> {
    if (this.fails > 0) {
      this.fails -= 1;
      throw new Error(`${method} ${requestPath} -> HTTP 401: Unauthorized`);
    }

    return { version: "1" };
  }
}

class DownClient implements Client {
  async req(): Promise<unknown> {
    throw new Error("connect ECONNREFUSED");
  }
}

test("waitReady tolerates a transient 401 inside the auth grace window", async () => {
  await assert.doesNotReject(
    waitReady({ prowlarr: new AuthFlakyClient(1) }, 5, 5),
  );
});

test("waitReady fails on a 401 after the auth grace window", async () => {
  await assert.rejects(
    waitReady({ prowlarr: new AuthFlakyClient(2) }, 5, 0),
    /HTTP 401/,
  );
});

test("waitReady reports sorted pending client names on deadline expiry", async () => {
  const clients = Object.fromEntries([
    ["zeta", new DownClient()],
    ["alpha", new DownClient()],
  ]);

  await assert.rejects(
    waitReady(clients, 0.05, 5),
    /timed out waiting for alpha, zeta: alpha: connect ECONNREFUSED/,
  );
});

test("preview never sends mutations even for forced writes", async (t) => {
  const fetch = t.mock.method(globalThis, "fetch", async () =>
    Response.json([]),
  );

  const client = new ServarrClient("http://localhost", "v1", "");
  client.preview = true;
  await client.req("GET", "tag");

  for (const method of ["POST", "PUT", "DELETE"]) {
    await client.req(method, "tag", { label: "sample" });
  }

  assert.equal(fetch.mock.callCount(), 1);
});
