// Run only against a disposable PostgreSQL cluster with the test fixture transport.
import { test } from "node:test";
import { setTimeout as delay } from "node:timers/promises";

import { withCleanup } from "../ts-lib/outcome.ts";
import {
  callTool,
  fixtureConfig,
  jsonResponse,
  listTools,
  mockState,
  searxBody,
} from "./test-support.ts";

test("controlled mixed load", async () => {
  let peak = 0;
  let active = 0;
  let attempts = 0;
  const service: number[] = [];

  mockState.handler = async (url) => {
    if (url.endsWith("/config")) return jsonResponse(fixtureConfig);
    const started = performance.now();
    attempts++;
    peak = Math.max(peak, ++active);

    return await withCleanup(
      async () => {
        await delay(url.includes("slow") ? 500 : 30);

        if (url.includes("limited")) {
          return new Response("", {
            headers: { "retry-after": "1" },
            status: 429,
          });
        }

        if (url.includes("hung")) {
          throw new DOMException("controlled timeout", "TimeoutError");
        }

        return jsonResponse(
          url.includes("/search?")
            ? searxBody({ results: [{ url: "https://example.org" }] })
            : JSON.stringify({
                data: { markdown: "fixture" },
                links: ["https://example.org"],
                success: true,
              }),
        );
      },
      () => {
        active--;
        service.push(performance.now() - started);
      },
    );
  };

  await listTools();

  for (const size of [1, 10, 50]) {
    for (const mode of ["cold", "warm", "fault"]) {
      attempts = peak = service.length = 0;
      const elapsed: number[] = [];
      const cpu = process.cpuUsage();
      const start = performance.now();

      const results = await Promise.all(
        Array.from({ length: size }, async (_, index) => {
          const id = size + "-" + index;
          const url = "https://origin" + (index % 5) + ".example/" + id;
          const before = performance.now();
          const fault = ["limited", "slow", "hung"][index % 3];
          const tool = ["search", "map", "scrape"][index % 3] ?? "search";
          let result;

          if (mode === "fault") {
            result = await callTool("search", { maxAge: 0, query: fault + id });
          } else if (tool === "search") {
            result = await callTool(tool, { query: id });
          } else {
            result = await callTool(tool, { url });
          }

          elapsed.push(performance.now() - before);
          return result.isError;
        }),
      );

      elapsed.sort((a, b) => a - b);
      const seconds = (performance.now() - start) / 1000;
      const failures = results.filter(Boolean).length;
      console.log(
        JSON.stringify({
          attempts,
          cpu: process.cpuUsage(cpu),
          failures,
          maxRssKiB: process.resourceUsage().maxRSS,
          mode,
          p50: elapsed[Math.ceil(size * 0.5) - 1],
          p95: elapsed[Math.ceil(size * 0.95) - 1],
          peak,
          seconds,
          serviceMs: service.reduce((a, b) => a + b, 0),
          size,
          successPerSecond: (size - failures) / seconds,
        }),
      );
    }
  }
});
