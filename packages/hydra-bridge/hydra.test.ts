import type { AddressInfo } from "node:net";

import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import path from "node:path";
import { test } from "node:test";

import {
  assertHttpUrl,
  extractCookieHeader,
  extractOutputs,
  parseFlakeRevision,
  readSecretFile,
  triggerJobset,
} from "./hydra.ts";

const SHA = "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678";

test("parseFlakeRevision extracts exact 40-hex revisions and rejects malformed URIs", () => {
  assert.equal(
    parseFlakeRevision(
      `git+http://127.0.0.1:24200/yi/nixos?ref=develop&rev=${SHA.toUpperCase()}`,
    ),
    SHA,
  );
  assert.equal(
    parseFlakeRevision(`path:/nix/store/aaaa-source?rev=${SHA}`),
    SHA,
  );
  assert.equal(parseFlakeRevision(null), null);
  assert.equal(parseFlakeRevision(""), null);
  assert.equal(parseFlakeRevision("not-a-uri"), null);
  assert.equal(
    parseFlakeRevision("git+http://127.0.0.1:24200/yi/nixos?ref=develop"),
    null,
  );
  assert.equal(
    parseFlakeRevision(
      `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA}&rev=${SHA}`,
    ),
    null,
  );
  assert.equal(
    parseFlakeRevision("git+http://127.0.0.1:24200/yi/nixos?rev=short"),
    null,
  );
  assert.equal(
    parseFlakeRevision(
      `git+http://127.0.0.1:24200/yi/nixos?rev=${"z".repeat(40)}`,
    ),
    null,
  );
});

test("extractOutputs sorts output names and skips non-string paths", () => {
  assert.deepEqual(
    extractOutputs({
      buildoutputs: {
        broken: {},
        doc: { path: "/nix/store/bbbb-doc" },
        out: { path: "/nix/store/aaaa-out" },
      },
      id: 1,
    }),
    {
      doc: "/nix/store/bbbb-doc",
      out: "/nix/store/aaaa-out",
    },
  );
});

test("assertHttpUrl permits http/https and rejects file/javascript", () => {
  assert.equal(
    assertHttpUrl("http://127.0.0.1:24204/eval/1").protocol,
    "http:",
  );
  assert.equal(assertHttpUrl("https://hydra.aset.love/").protocol, "https:");
  assert.throws(() => assertHttpUrl("file:///etc/passwd"));
});

test("extractCookieHeader strips attributes and joins pairs", () => {
  const headers = new Headers();
  headers.append("set-cookie", "hydra_session=abc123; Path=/; HttpOnly");
  headers.append("set-cookie", "csrf=xyz; Secure");
  assert.equal(extractCookieHeader(headers), "hydra_session=abc123; csrf=xyz");
});

test("readSecretFile strips single trailing newline and rejects multiline", () => {
  const directory = mkdtempSync(path.join(tmpdir(), "hydra-bridge-secret-"));

  try {
    const clean = path.join(directory, "clean");
    const secret = String.raw`s3cr3t"quote\slash`;
    writeFileSync(clean, `${secret}\n`);
    assert.equal(readSecretFile(clean), secret);

    const bad = path.join(directory, "bad");
    writeFileSync(bad, "line1\nline2\n");
    assert.throws(() => readSecretFile(bad));

    const empty = path.join(directory, "empty");
    writeFileSync(empty, "\n");
    assert.throws(() => readSecretFile(empty));
  } finally {
    rmSync(directory, { force: true, recursive: true });
  }
});

test("triggerJobset authenticates custom username, passes force, and rejects disallowed branches", async () => {
  await assert.rejects(
    triggerJobset({
      allowedBranches: ["main", "develop"],
      branch: "feature/x",
      hydraUrl: "http://127.0.0.1:1",
      password: "pw",
      project: "nixos",
      username: "forgejo-trigger",
    }),
    /unsupported ref 'feature\/x'/,
  );

  let loginBody: unknown = null;
  let pushUrl: string | undefined;
  let pushCookie: string | undefined;

  const server = createServer((request, response) => {
    const chunks: Buffer[] = [];
    request.on("data", (chunk: Buffer) => {
      chunks.push(chunk);
    });
    request.on("end", () => {
      if (request.url === "/login" && request.method === "POST") {
        loginBody = JSON.parse(Buffer.concat(chunks).toString("utf8"));
        response.writeHead(302, {
          Location: "/current-user",
          "Set-Cookie": "hydra_session=tok123; Path=/; HttpOnly",
        });
        response.end();
        return;
      }

      pushUrl = request.url;
      pushCookie = request.headers.cookie;
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(JSON.stringify({ jobsetsTriggered: ["nixos:develop"] }));
    });
  });

  await new Promise<void>((resolve) => {
    server.listen(0, "127.0.0.1", resolve);
  });

  try {
    const { port } = server.address() as AddressInfo;
    const result = await triggerJobset({
      allowedBranches: ["main", "develop"],
      branch: "develop",
      force: true,
      hydraUrl: `http://127.0.0.1:${port}`,
      password: "secret-password",
      project: "nixos",
      username: "forgejo-trigger",
    });

    assert.deepEqual(loginBody, {
      password: "secret-password",
      username: "forgejo-trigger",
    });
    assert.equal(pushUrl, "/api/push?jobsets=nixos%3Adevelop&force=1");
    assert.equal(pushCookie, "hydra_session=tok123");
    assert.deepEqual(result, { jobsetsTriggered: ["nixos:develop"] });
  } finally {
    server.close();
  }
});
