import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { chmodSync, existsSync, rmSync, writeFileSync } from "node:fs";
import {
  createServer,
  type IncomingMessage,
  type ServerResponse,
} from "node:http";
import path from "node:path";
import { after, afterEach, test } from "node:test";

import { fromPromise, withCleanup } from "../ts-lib/outcome.ts";
import { extract, sandboxArguments, selection } from "./binary.ts";
import { inputLimit } from "./limits.ts";
import { closePool, transaction } from "./postgres.ts";

function setEnvironment(name: string, value: string | undefined) {
  if (value === undefined) delete process.env[name];
  else process.env[name] = value;
}

function withResourceServer(
  handler: (request: IncomingMessage, response: ServerResponse) => void,
) {
  const testRoot = process.env["TMPDIR"] ?? "/tmp";

  const socketPath = path.join(
    testRoot,
    `fc-res-${process.pid}-${randomUUID().slice(0, 8)}.sock`,
  );

  const server = createServer(handler);

  return {
    async close() {
      await new Promise<void>((resolve) => {
        server.close(() => {
          resolve();
        });
      });
      rmSync(socketPath, { force: true });
    },
    async listen() {
      rmSync(socketPath, { force: true });
      await new Promise<void>((resolve) => {
        server.listen(socketPath, resolve);
      });
      return socketPath;
    },
  };
}

afterEach(async () => {
  await fromPromise(
    transaction(async (tx) => {
      await tx.query("DELETE FROM mcp_v1.permits");
      await tx.query("DELETE FROM mcp_v1.pacing");
    }),
  );
});

after(async () => {
  await closePool();
});

const hasRun = (list: string[], run: string[]) =>
  list.some((_, start) =>
    run.every((item, offset) => list[start + offset] === item),
  );

const segment = (value: string) => {
  const parsed = selection(value);
  assert.ok(parsed);
  return parsed;
};

const sandbox = {
  limits: "/limits",
  model: "/speech-model",
  processors: "/processors/bin",
  worker: "/worker/extract.ts",
};

test("selection accepts documents, PDF pages and bounded audio windows", () => {
  assert.equal(selection(undefined), null);
  assert.deepEqual(selection("document"), { kind: "document", page: 1 });
  assert.deepEqual(selection("page:11"), {
    kind: "document",
    page: 11,
    pdfOnly: true,
  });
  assert.deepEqual(selection("seconds:10-910"), {
    duration: 900,
    kind: "media",
    start: 10,
  });

  for (const invalid of [
    7,
    "page:0",
    "page:1234567",
    "seconds:1-902",
    "seconds:2-2",
    "seconds:5-1",
  ]) {
    assert.throws(() => selection(invalid), String(invalid));
  }
});

test("the sandbox mounts the store read-only and the speech model only for media", () => {
  const documentArguments = sandboxArguments(segment("document"), sandbox);
  const mediaArguments = sandboxArguments(segment("seconds:0-30"), sandbox);

  for (const arguments_ of [documentArguments, mediaArguments]) {
    assert.ok(
      hasRun(arguments_, [
        "--unshare-all",
        "--die-with-parent",
        "--new-session",
        "--clearenv",
      ]),
    );
    assert.ok(hasRun(arguments_, ["--ro-bind", "/nix/store", "/nix/store"]));
    assert.ok(hasRun(arguments_, ["--setenv", "PATH", sandbox.processors]));
  }

  assert.equal(documentArguments.includes(sandbox.model), false);
  assert.ok(hasRun(mediaArguments, ["--ro-bind", sandbox.model, "/model"]));
  assert.equal(
    sandboxArguments(segment("seconds:0-30"), {
      ...sandbox,
      model: undefined,
    }).includes("/model"),
    false,
  );
});

test("the worker limits admit the largest accepted input", () => {
  const chosen = segment("page:11");
  const arguments_ = sandboxArguments(chosen, sandbox);
  assert.ok(arguments_.includes(`--fsize=${inputLimit(true)}`));
  const command = arguments_.slice(arguments_.indexOf("--") + 1);
  assert.equal(command[0], process.execPath);
  assert.deepEqual(JSON.parse(command.at(-1) ?? ""), chosen);
});

test("extract rejects missing or invalid resource socket and policy failures before parsing", async () => {
  const document = segment("document");
  const originalSocket = process.env["FIRECRAWL_RESOURCE_SOCKET"];

  await withCleanup(
    async () => {
      delete process.env["FIRECRAWL_RESOURCE_SOCKET"];
      await assert.rejects(
        extract("https://example.org/doc.pdf", document),
        /resource_service_unavailable/,
      );

      process.env["FIRECRAWL_RESOURCE_SOCKET"] = "relative/socket";
      await assert.rejects(
        extract("https://example.org/doc.pdf", document),
        /resource_service_unavailable/,
      );
    },
    () => {
      setEnvironment("FIRECRAWL_RESOURCE_SOCKET", originalSocket);
    },
  );

  const cases: {
    body?: Buffer;
    headers: Record<string, string>;
    pattern: RegExp;
    status: number;
  }[] = [
    {
      headers: { "x-resource-policy": "allowed" },
      pattern: /resource_rejected HTTP 403/,
      status: 403,
    },
    {
      headers: {},
      pattern: /resource_rejected HTTP 200/,
      status: 200,
    },
    {
      headers: { "x-resource-policy": "allowed" },
      pattern: /missing_final_url/,
      status: 200,
    },
    {
      headers: {
        "x-final-url": "ftp://example.org/a",
        "x-resource-policy": "allowed",
      },
      pattern: /invalid_final_url/,
      status: 200,
    },
    {
      headers: {
        "content-type": "text/html; charset=utf-8",
        "x-final-url": "https://example.org/a",
        "x-resource-policy": "allowed",
      },
      pattern: /segment_requires_non_html/,
      status: 200,
    },
    {
      headers: {
        "content-encoding": "gzip",
        "content-type": "application/pdf",
        "x-final-url": "https://example.org/a",
        "x-resource-policy": "allowed",
      },
      pattern: /encoded_body/,
      status: 200,
    },
  ];

  for (const testCase of cases) {
    const server = withResourceServer((_request, response) => {
      response.writeHead(testCase.status, testCase.headers);
      response.end(testCase.body ?? "ok");
    });

    await withCleanup(
      async () => {
        process.env["FIRECRAWL_RESOURCE_SOCKET"] = await server.listen();
        await assert.rejects(
          extract("https://example.org/doc.pdf", document),
          testCase.pattern,
        );
      },
      async () => {
        setEnvironment("FIRECRAWL_RESOURCE_SOCKET", originalSocket);
        await server.close();
      },
    );
  }
});

test("extract cancels oversized resource streams, verifies sourceVersion before parsing, and emits provenance", async () => {
  const originalSocket = process.env["FIRECRAWL_RESOURCE_SOCKET"];
  const originalSandbox = process.env["FIRECRAWL_SANDBOX"];

  const oversized = withResourceServer((_request, response) => {
    response.on("error", () => {});
    response.writeHead(200, {
      "content-type": "application/pdf",
      "x-final-url": "https://example.org/big.pdf",
      "x-resource-policy": "allowed",
    });
    const chunk = Buffer.alloc(1024 * 1024);

    for (let index = 0; index <= 32 && !response.destroyed; index++) {
      response.write(chunk);
    }

    if (!response.destroyed) response.end();
  });

  await withCleanup(
    async () => {
      process.env["FIRECRAWL_RESOURCE_SOCKET"] = await oversized.listen();
      await assert.rejects(
        extract("https://example.org/big.pdf", segment("document")),
        /input_limit/,
      );
    },
    async () => {
      setEnvironment("FIRECRAWL_RESOURCE_SOCKET", originalSocket);
      await oversized.close();
    },
  );

  const payload = Buffer.from("hello pdf");
  const expectedDigest = `sha256:${createHash("sha256").update(payload).digest("hex")}`;
  const temporaryDirectory = process.env["TMPDIR"] ?? "/tmp";

  const markerPath = path.join(
    temporaryDirectory,
    `sandbox-ran-${process.pid}`,
  );

  const shimPath = path.join(
    temporaryDirectory,
    `sandbox-shim-${process.pid}.mjs`,
  );

  writeFileSync(
    shimPath,
    `#!${process.execPath}
import { writeFileSync } from "node:fs";
writeFileSync(${JSON.stringify(markerPath)}, "ran");
process.stdout.write(JSON.stringify({ content: { pages: [{ page: 2, text: "p2" }], total: 5 }, processor: "pdf" }));
`,
  );
  chmodSync(shimPath, 0o755);

  const resourceServer = withResourceServer((_request, response) => {
    response.writeHead(200, {
      "content-type": "application/pdf",
      etag: '"v1-etag"',
      "last-modified": "Mon, 01 Jan 2024 00:00:00 GMT",
      "x-final-url": "https://example.org/final.pdf",
      "x-resource-policy": "allowed",
    });
    response.end(payload);
  });

  await withCleanup(
    async () => {
      rmSync(markerPath, { force: true });
      process.env["FIRECRAWL_RESOURCE_SOCKET"] = await resourceServer.listen();
      process.env["FIRECRAWL_SANDBOX"] = shimPath;

      await assert.rejects(
        extract("https://example.org/doc.pdf", segment("page:2"), "sha256:bad"),
        /source_version_mismatch/,
      );
      assert.equal(existsSync(markerPath), false);

      const envelope = JSON.parse(
        await extract(
          "https://example.org/doc.pdf",
          segment("page:2"),
          expectedDigest,
        ),
      ) as Record<string, unknown>;

      assert.equal(existsSync(markerPath), true);
      assert.equal(envelope["sourceVersion"], expectedDigest);
      assert.equal(envelope["etag"], '"v1-etag"');
      assert.equal(envelope["finalUrl"], "https://example.org/final.pdf");
      assert.deepEqual(envelope["range"], {
        end: 2,
        start: 2,
        total: 5,
        unit: "pages",
      });

      const byEtag = JSON.parse(
        await extract(
          "https://example.org/doc.pdf",
          segment("page:2"),
          '"v1-etag"',
        ),
      ) as Record<string, unknown>;

      assert.equal(byEtag["etag"], '"v1-etag"');
    },
    async () => {
      rmSync(markerPath, { force: true });
      rmSync(shimPath, { force: true });
      setEnvironment("FIRECRAWL_SANDBOX", originalSandbox);
      setEnvironment("FIRECRAWL_RESOURCE_SOCKET", originalSocket);
      await resourceServer.close();
    },
  );
});
