import type { Readable, Writable } from "node:stream";

// Run against a disposable PostgreSQL cluster (`node --test benchmark.ts`).
import { type ChildProcessByStdio, spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import {
  chmodSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import {
  createServer,
  type IncomingMessage,
  type ServerResponse,
} from "node:http";
import os from "node:os";
import path from "node:path";
import * as readline from "node:readline";
import { test } from "node:test";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";

import { isRecord } from "../ts-lib/guards.ts";
import {
  fromPromise,
  parseJson,
  Result,
  withCleanup,
} from "../ts-lib/outcome.ts";
import { closePool, transaction } from "./postgres.ts";

interface BenchMetrics {
  activePeak: number;
  activeTotalPeak: number;
  attempts: number;
}

interface WorkerClient {
  call(name: string, arguments_: Record<string, unknown>): Promise<boolean>;
  close(): Promise<void>;
  readonly pid: number;
}

const FIXTURE_CONFIG = JSON.stringify({
  categories: ["general"],
  engines: [
    {
      categories: ["general"],
      enabled: true,
      name: "duckduckgo",
      paging: true,
      shortcut: "ddg",
      time_range_support: true,
    },
  ],
});

const SEARX_OK = JSON.stringify({
  results: [{ engine: "duckduckgo", title: "ok", url: "https://example.org" }],
});

function buildBenchmarkRequest(mode: string, size: number, index: number) {
  if (mode === "warm") {
    return { arguments_: { query: "warm-shared" }, name: "search" };
  }

  const id = `${size}-${index}`;

  if (mode === "fault") {
    const kind =
      ["limited", "slow", "hung", "slow", "slow", "hung"][index % 6] ?? "slow";

    return {
      arguments_: { maxAge: 0, query: `${kind}-${id}` },
      name: "search",
    };
  }

  if (mode === "media" && index % 5 === 0) {
    return {
      arguments_: {
        maxAge: 0,
        segment: "seconds:0-2",
        url: `https://origin${index % 2}.example/media-${index}`,
      },
      name: "scrape",
    };
  }

  const tool = ["search", "map", "scrape"][index % 3] ?? "search";

  return tool === "search"
    ? { arguments_: { query: `${mode}-${id}` }, name: "search" }
    : {
        arguments_: { url: `https://origin${index % 5}.example/${mode}/${id}` },
        name: tool,
      };
}

function createResourceSocket(socketPath: string) {
  const server = createServer(
    (_request: IncomingMessage, response: ServerResponse) => {
      response.writeHead(200, {
        "content-type": "audio/wav",
        "x-final-url": "https://example.org/audio.wav",
        "x-resource-policy": "allowed",
      });
      response.end(Buffer.from("RIFF0000WAVE"));
    },
  );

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
    },
  };
}

function createUpstreamServer() {
  let active = 0;
  let totalPeak = 0;
  let attempts = 0;

  const server = createServer((request, response) => {
    void handleUpstream(request, response);
  });

  async function handleUpstream(
    request: IncomingMessage,
    response: ServerResponse,
  ) {
    const requestUrl = request.url ?? "/";

    if (requestUrl === "/config") {
      response.writeHead(200, { "content-type": "application/json" });
      response.end(FIXTURE_CONFIG);
      return;
    }

    attempts += 1;
    active += 1;
    totalPeak = Math.max(totalPeak, active);

    await withCleanup(
      async () => {
        if (requestUrl.includes("hung")) {
          await delay(400);
          response.destroy();
          return;
        }

        if (requestUrl.includes("limited")) {
          response.writeHead(429, { "retry-after": "1" });
          response.end("");
          return;
        }

        await delay(requestUrl.includes("slow") ? 350 : 25);
        response.writeHead(200, { "content-type": "application/json" });
        response.end(
          requestUrl.startsWith("/search?")
            ? SEARX_OK
            : JSON.stringify({
                data: { markdown: "fixture" },
                links: ["https://example.org"],
                success: true,
              }),
        );
      },
      () => {
        active -= 1;
      },
    );
  }

  return {
    async close() {
      await new Promise<void>((resolve) => {
        server.close(() => {
          resolve();
        });
      });
    },
    metrics(): BenchMetrics {
      return {
        activePeak: totalPeak,
        activeTotalPeak: totalPeak,
        attempts,
      };
    },
    resetMetrics() {
      attempts = 0;
      totalPeak = 0;
    },
    async start() {
      await new Promise<void>((resolve) => {
        server.listen(0, "127.0.0.1", resolve);
      });
      const address = server.address();

      if (!address || typeof address === "string") {
        throw new Error("Failed to bind upstream benchmark server");
      }

      return `http://127.0.0.1:${address.port}`;
    },
  };
}

function peakRssKiB(pid: number): number {
  const outcome = Result.try(() => readFileSync(`/proc/${pid}/status`, "utf8"));

  if (Result.isFailure(outcome)) return 0;
  const match = /^VmHWM:\s+(\d+)\s+kB$/m.exec(outcome.success);
  return match ? Number(match[1]) : 0;
}

function percentile(sorted: number[], ratio: number): number {
  return sorted.length === 0
    ? 0
    : (sorted[Math.max(0, Math.ceil(sorted.length * ratio) - 1)] ?? 0);
}

async function resetCoordinatorTables() {
  await transaction(async (tx) => {
    await tx.query("DELETE FROM mcp_v1.permits");
    await tx.query("DELETE FROM mcp_v1.pacing");
  });
}

function roundTenths(value: number): number {
  return Math.round(value * 10) / 10;
}

async function runBenchmarkCase(
  cohort: WorkerClient[],
  upstream: ReturnType<typeof createUpstreamServer>,
  mode: string,
  size: number,
) {
  await resetCoordinatorTables();
  upstream.resetMetrics();
  const elapsed: number[] = [];
  const mediaElapsed: number[] = [];
  const searchElapsed: number[] = [];
  const startedAt = performance.now();

  const results = await Promise.all(
    Array.from({ length: size }, async (_, index) => {
      const worker = cohort[index % cohort.length]!;
      const request = buildBenchmarkRequest(mode, size, index);
      const before = performance.now();
      const isError = await worker.call(request.name, request.arguments_);
      const durationMs = performance.now() - before;
      elapsed.push(durationMs);

      if (mode === "media") {
        if (request.name === "scrape") mediaElapsed.push(durationMs);
        else searchElapsed.push(durationMs);
      }

      return isError;
    }),
  );

  elapsed.sort((left, right) => left - right);
  mediaElapsed.sort((left, right) => left - right);
  searchElapsed.sort((left, right) => left - right);

  const seconds = (performance.now() - startedAt) / 1000;
  const failures = results.filter(Boolean).length;
  const maxRssKiB = Math.max(...cohort.map((worker) => peakRssKiB(worker.pid)));
  const metrics = upstream.metrics();

  const summary = JSON.stringify({
    attempts: metrics.attempts,
    failures,
    maxRssKiB,
    ...(mediaElapsed.length > 0 && {
      mediaP50Ms: roundTenths(percentile(mediaElapsed, 0.5)),
    }),
    mode,
    p50Ms: roundTenths(percentile(elapsed, 0.5)),
    p95Ms: roundTenths(percentile(elapsed, 0.95)),
    peakUpstreamActive: metrics.activeTotalPeak,
    processes: cohort.length,
    ...(searchElapsed.length > 0 && {
      searchP50Ms: roundTenths(percentile(searchElapsed, 0.5)),
    }),
    seconds: Math.round(seconds * 1000) / 1000,
    size,
    throughputPerSec: roundTenths((size - failures) / seconds),
  });

  console.log(summary);
}

async function spawnWorker(
  environment: Record<string, string>,
): Promise<WorkerClient> {
  const entrypoint = fileURLToPath(
    new URL("firecrawl-mcp.ts", import.meta.url),
  );

  const child: ChildProcessByStdio<Writable, Readable, Readable> = spawn(
    process.execPath,
    [entrypoint],
    {
      env: { ...process.env, ...environment },
      stdio: ["pipe", "pipe", "pipe"],
    },
  );

  let nextId = 1;
  const pending = new Map<number, (payload: unknown) => void>();
  const reader = readline.createInterface({ input: child.stdout });

  reader.on("line", (line) => {
    const parsed = parseJson(line);
    if (Result.isFailure(parsed) || !isRecord(parsed.success)) return;
    const id = parsed.success["id"];
    if (typeof id !== "number") return;
    const resolve = pending.get(id);
    if (!resolve) return;
    pending.delete(id);
    resolve(parsed.success["result"]);
  });

  const rpc = (method: string, parameters: unknown) =>
    new Promise<unknown>((resolve, reject) => {
      const id = nextId;
      nextId += 1;
      pending.set(id, resolve);

      if (!child.stdin.writable) {
        pending.delete(id);
        reject(new Error("worker stdin closed"));
        return;
      }

      child.stdin.write(
        `${JSON.stringify({ id, jsonrpc: "2.0", method, params: parameters })}\n`,
      );
    });

  await rpc("initialize", { protocolVersion: "2025-06-18" });
  await rpc("tools/list", {});

  return {
    async call(name, arguments_) {
      const result = await rpc("tools/call", { arguments: arguments_, name });
      return isRecord(result) && result["isError"] === true;
    },
    async close() {
      reader.close();
      child.stdin.end();
      await fromPromise(
        new Promise<void>((resolve) => {
          child.once("exit", () => {
            resolve();
          });
        }),
      );
    },
    pid: child.pid ?? 0,
  };
}

test("multi-process controlled mixed load", async () => {
  const workdir = mkdtempSync(
    path.join(process.env["TMPDIR"] ?? os.tmpdir(), "fc-bench-"),
  );

  const socketPath = path.join(workdir, "resource.sock");
  const shimPath = path.join(workdir, "sandbox-shim.mjs");
  const scope = randomUUID();

  writeFileSync(
    shimPath,
    `#!${process.execPath}
import { setTimeout as delay } from "node:timers/promises";
const seg = JSON.parse(process.argv.at(-1) ?? "{}");
if (seg.kind === "media") await delay(200);
process.stdout.write(JSON.stringify({ content: [{ endMs: 2000, startMs: 0, text: "bench" }], processor: "wav" }));
`,
  );
  chmodSync(shimPath, 0o755);

  const upstream = createUpstreamServer();
  const resource = createResourceSocket(socketPath);

  await withCleanup(
    async () => {
      const upstreamUrl = await upstream.start();
      await resource.listen();

      const baseEnvironment = {
        FIRECRAWL_API_URL: upstreamUrl,
        FIRECRAWL_CACHE_SCOPE: scope,
        FIRECRAWL_DISABLE_ASYNC: "1",
        FIRECRAWL_EXTRACT: fileURLToPath(
          new URL("extract.ts", import.meta.url),
        ),
        FIRECRAWL_PRLIMIT: shimPath,
        FIRECRAWL_PROCESSORS: "",
        FIRECRAWL_RESOURCE_SOCKET: socketPath,
        FIRECRAWL_SANDBOX: shimPath,
        FIRECRAWL_SPEECH_MODEL: shimPath,
        SEARXNG_URL: upstreamUrl,
      };

      const maxWorkers = 4;

      const workers = await Promise.all(
        Array.from({ length: maxWorkers }, async () =>
          spawnWorker(baseEnvironment),
        ),
      );

      await withCleanup(
        async () => {
          await workers[0]?.call("search", { query: "warm-shared" });

          for (const size of [1, 10, 50]) {
            const cohort = workers.slice(0, size === 1 ? 1 : maxWorkers);

            for (const mode of ["warm", "cold", "fault", "media"]) {
              await runBenchmarkCase(cohort, upstream, mode, size);
            }
          }
        },
        async () => {
          await Promise.all(workers.map((worker) => worker.close()));
          await resetCoordinatorTables();
          await transaction((tx) =>
            tx.query(
              "DELETE FROM mcp_v1.results WHERE scope = session_user::text || ':' || $1",
              [scope],
            ),
          );
          await closePool();
        },
      );
    },
    async () => {
      await upstream.close();
      await resource.close();
      rmSync(workdir, { force: true, recursive: true });
    },
  );
});
