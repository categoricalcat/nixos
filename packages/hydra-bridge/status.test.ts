import type { AddressInfo, Socket } from "node:net";

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createServer } from "node:http";
import { test } from "node:test";

import {
  extractRunningSteps,
  type HydraBuild,
  type HydraEvaluation,
} from "./hydra.ts";
import { decideStatus, waitForRevision, watchBuild } from "./status.ts";

const SHA1 = "1".repeat(40);
const SHA2 = "2".repeat(40);

const makeBuild = (
  id: number,
  job: string,
  status = 0,
  finished = 1,
  drvPath?: string,
): HydraBuild => ({
  buildoutputs: { out: { path: `/nix/store/${"b".repeat(32)}-${job}` } },
  buildstatus: finished === 1 ? status : null,
  drvpath: drvPath ?? `/nix/store/${"a".repeat(32)}-${job}.drv`,
  finished,
  id,
  job,
});

const mulberry32 = (seed: number) => {
  let state = seed;

  return () => {
    state = Math.trunc(state + 0x6d_2b_79_f5);
    let value = state;
    value = Math.imul(value ^ (value >>> 15), value | 1);
    value ^= value + Math.imul(value ^ (value >>> 7), value | 61);
    return ((value ^ (value >>> 14)) >>> 0) / 4_294_967_296;
  };
};

const shuffle = <T>(items: readonly T[], random: () => number): T[] => {
  const remaining = [...items];
  const picked: T[] = [];

  while (remaining.length > 0) {
    const [item] = remaining.splice(Math.floor(random() * remaining.length), 1);
    if (item !== undefined) picked.push(item);
  }

  return picked;
};

test("exact rev and expected jobs parity succeeds", () => {
  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 10 },
  ];
  const builds = new Map<number, HydraBuild[]>([
    [10, [makeBuild(1, "nixos-yifuwuqi"), makeBuild(2, "deploy-yifuwuqi")]],
  ]);
  const expected = {
    "deploy-yifuwuqi": {
      drvPath: `/nix/store/${"a".repeat(32)}-deploy-yifuwuqi.drv`,
    },
    "nixos-yifuwuqi": {
      drvPath: `/nix/store/${"a".repeat(32)}-nixos-yifuwuqi.drv`,
    },
  };
  const decision = decideStatus(evaluations, builds, SHA1, expected);
  assert.equal(decision.state, "success");
  assert.equal(decision.eval_id, 10);
  assert.deepEqual(decision.missing, []);
  assert.deepEqual(decision.failed, []);
  assert.deepEqual(decision.mismatched, []);
});

test("missing job blocks green status", () => {
  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 10 },
  ];
  const builds = new Map<number, HydraBuild[]>([
    [10, [makeBuild(1, "nixos-yifuwuqi")]],
  ]);
  const decision = decideStatus(evaluations, builds, SHA1, [
    "nixos-yifuwuqi",
    "deploy-yifuwuqi",
  ]);
  assert.equal(decision.state, "failure");
  assert.deepEqual(decision.missing, ["deploy-yifuwuqi"]);
});

test("failed job blocks green status", () => {
  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 10 },
  ];
  const builds = new Map<number, HydraBuild[]>([
    [
      10,
      [makeBuild(1, "nixos-yifuwuqi", 0), makeBuild(2, "deploy-yifuwuqi", 1)],
    ],
  ]);
  const decision = decideStatus(evaluations, builds, SHA1, [
    "nixos-yifuwuqi",
    "deploy-yifuwuqi",
  ]);
  assert.equal(decision.state, "failure");
  assert.deepEqual(decision.failed, ["deploy-yifuwuqi"]);
});

test("wrong SHA with identical outputs fails closed", () => {
  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 10 },
  ];
  const builds = new Map<number, HydraBuild[]>([
    [10, [makeBuild(1, "nixos-yifuwuqi")]],
  ]);
  const decision = decideStatus(evaluations, builds, SHA2, ["nixos-yifuwuqi"]);
  assert.equal(decision.state, "failure");
  assert.equal(decision.eval_id, null);
});

test("drvPath mismatch blocks green status", () => {
  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 10 },
  ];
  const builds = new Map<number, HydraBuild[]>([
    [
      10,
      [
        makeBuild(
          1,
          "nixos-yifuwuqi",
          0,
          1,
          `/nix/store/${"c".repeat(32)}-wrong.drv`,
        ),
      ],
    ],
  ]);
  const decision = decideStatus(evaluations, builds, SHA1, {
    "nixos-yifuwuqi": {
      drvPath: `/nix/store/${"a".repeat(32)}-nixos-yifuwuqi.drv`,
    },
  });
  assert.equal(decision.state, "failure");
  assert.deepEqual(decision.mismatched, ["nixos-yifuwuqi"]);
});

test("unfinished job reports pending status", () => {
  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 10 },
  ];
  const builds = new Map<number, HydraBuild[]>([
    [
      10,
      [
        makeBuild(1, "nixos-yifuwuqi", 0, 1),
        makeBuild(2, "deploy-yifuwuqi", 0, 0),
      ],
    ],
  ]);
  const decision = decideStatus(evaluations, builds, SHA1, [
    "nixos-yifuwuqi",
    "deploy-yifuwuqi",
  ]);
  assert.equal(decision.state, "pending");
  assert.match(decision.description, /1 pending/);
});

test("conflicting duplicate builds fail with error", () => {
  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 10 },
  ];
  const builds = new Map<number, HydraBuild[]>([
    [10, [makeBuild(1, "a", 0), makeBuild(2, "a", 1)]],
  ]);
  const decision = decideStatus(evaluations, builds, SHA1, ["a"]);
  assert.equal(decision.state, "error");
  assert.deepEqual(decision.mismatched, ["a"]);
});

test("property: duplicate and reordered deliveries never alter the decision", () => {
  const random = mulberry32(0x20_26_12_17);
  const evaluation1: HydraEvaluation = {
    flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`,
    id: 10,
  };
  const evaluation2: HydraEvaluation = {
    flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA2}`,
    id: 11,
  };
  const builds1 = [makeBuild(1, "a"), makeBuild(2, "b"), makeBuild(3, "c")];
  const builds2 = [
    makeBuild(1, "a"),
    makeBuild(4, "b", 2),
    makeBuild(5, "c", 0),
  ];
  const baseline1 = decideStatus(
    [evaluation1, evaluation2],
    new Map([
      [10, builds1],
      [11, builds2],
    ]),
    SHA1,
    ["a", "b", "c"],
  );
  const baseline2 = decideStatus(
    [evaluation1, evaluation2],
    new Map([
      [10, builds1],
      [11, builds2],
    ]),
    SHA2,
    ["a", "b", "c"],
  );
  assert.equal(baseline1.state, "success");
  assert.equal(baseline2.state, "failure");

  for (let index = 0; index < 100; index += 1) {
    const shuffledEvaluations = shuffle(
      [evaluation1, evaluation2, evaluation1, evaluation2],
      random,
    );
    const shuffledBuilds = new Map<number, HydraBuild[]>([
      [10, shuffle([...builds1, ...builds1], random)],
      [11, shuffle([...builds2, ...builds2], random)],
    ]);
    assert.deepEqual(
      decideStatus(shuffledEvaluations, shuffledBuilds, SHA1, ["a", "b", "c"]),
      baseline1,
    );
    assert.deepEqual(
      decideStatus(shuffledEvaluations, shuffledBuilds, SHA2, ["a", "b", "c"]),
      baseline2,
    );
  }
});

test("waitForRevision polls pending eval -> success and reports eval errors", async () => {
  let pollCount = 0;
  let mode: "eval-error" | "normal" = "normal";

  const server = createServer((request, response) => {
    response.writeHead(200, { "Content-Type": "application/json" });

    if (request.url === "/jobset/nixos/develop/evals") {
      pollCount += 1;

      if (mode === "eval-error" || pollCount === 1) {
        response.end(JSON.stringify({ evals: [] }));
        return;
      }

      response.end(
        JSON.stringify({
          evals: [
            { flake: `git+http://127.0.0.1/yi/nixos?rev=${SHA1}`, id: 5 },
          ],
        }),
      );
      return;
    }

    if (request.url === "/eval/5/builds") {
      const finished = pollCount >= 3 ? 1 : 0;
      response.end(
        JSON.stringify([makeBuild(1, "nixos-yifuwuqi", 0, finished)]),
      );
      return;
    }

    if (request.url === "/jobset/nixos/develop") {
      const nowSeconds = Math.floor(Date.now() / 1000);

      if (mode === "eval-error") {
        const body = JSON.stringify({
          errormsg: "flake syntax error",
          fetcherrormsg: "",
          lastcheckedtime: nowSeconds + 10,
          starttime: null,
          triggertime: null,
        });
        response.end(body);
        return;
      }

      const body = JSON.stringify({
        errormsg: "",
        fetcherrormsg: "",
        lastcheckedtime: 0,
        starttime: nowSeconds,
        triggertime: null,
      });
      response.end(body);
      return;
    }

    response.end("{}");
  });

  await new Promise<void>((resolve) => {
    server.listen(0, "127.0.0.1", resolve);
  });

  try {
    const { port } = server.address() as AddressInfo;
    const progress: string[] = [];
    const ok = await waitForRevision({
      hydraUrl: `http://127.0.0.1:${port}`,
      jobset: "develop",
      onProgress: (message) => {
        progress.push(message);
      },
      pollMs: 10,
      project: "nixos",
      publicHydraUrl: "https://hydra.aset.love",
      revision: SHA1,
      timeoutMs: 5000,
    });

    assert.equal(ok.decision.state, "success");
    assert.equal(ok.decision.eval_id, 5);
    assert.equal(ok.target_url, "https://hydra.aset.love/eval/5");
    assert.ok(progress.length >= 2);

    mode = "eval-error";
    const failed = await waitForRevision({
      hydraUrl: `http://127.0.0.1:${port}`,
      jobset: "develop",
      pollMs: 10,
      project: "nixos",
      publicHydraUrl: "https://hydra.aset.love",
      revision: SHA2,
      timeoutMs: 5000,
    });

    assert.equal(failed.decision.state, "failure");
    assert.match(failed.decision.description, /flake syntax error/);
  } finally {
    server.close();
  }
});

test("waitForRevision evalOnly selects newly built/pending jobs and watchBuild streams raw logs", async () => {
  let buildPoll = 0;

  const server = createServer((request, response) => {
    if (request.url === "/jobset/nixos/develop/evals") {
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(
        JSON.stringify({
          evals: [
            {
              flake: `git+http://127.0.0.1/yi/nixos?rev=${SHA1}`,
              id: 5,
              timestamp: 2000,
            },
          ],
        }),
      );
      return;
    }

    if (request.url === "/eval/5/builds") {
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(
        JSON.stringify([
          { ...makeBuild(1, "cached-old", 0, 1), timestamp: 1000 },
          { ...makeBuild(88, "new-fast", 0, 1), timestamp: 2000 },
          { ...makeBuild(89, "pending-job", 0, 0), timestamp: 2000 },
        ]),
      );
      return;
    }

    if (request.url === "/build/89") {
      buildPoll += 1;
      response.writeHead(200, { "Content-Type": "application/json" });
      const finished = buildPoll >= 2 ? 1 : 0;
      response.end(
        JSON.stringify({
          ...makeBuild(89, "pending-job", 0, finished),
          starttime: 2010,
          stoptime: 2025,
        }),
      );
      return;
    }

    if (request.url === "/build/89/log/raw") {
      response.writeHead(302, { Location: "/log/89-raw" });
      response.end();
      return;
    }

    if (request.url === "/log/89-raw") {
      response.writeHead(200, { "Content-Type": "text/plain" });
      response.end("step 1 ok\nstep 2 ok\n");
      return;
    }

    if (request.url === "/build/90") {
      if (request.headers.accept === "application/json") {
        response.writeHead(200, { "Content-Type": "application/json" });
        response.end(JSON.stringify(makeBuild(90, "broken-dep", 2, 1)));
      } else {
        response.writeHead(200, { "Content-Type": "text/html" });
        response.end(
          '<h3>Failed build steps</h3><table><tr><td><a href="http://127.0.0.1/build/90/step/11">11</a></td><td><a href="http://127.0.0.1/build/90/step/11/log">log</a>, <a href="http://127.0.0.1/build/90/step/11/log/raw">raw</a></td></tr></table>',
        );
      }

      return;
    }

    if (request.url === "/build/90/step/11") {
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(
        JSON.stringify({
          drvpath: "/nix/store/aaaa-broken-dep.drv",
          machine: "yitaishi",
          stepnr: 11,
        }),
      );
      return;
    }

    if (request.url === "/build/90/step/11/log/raw") {
      response.writeHead(200, { "Content-Type": "text/plain" });
      response.end("ERROR: substituteStream failed\n");
      return;
    }

    response.writeHead(404);
    response.end("not found");
  });

  await new Promise<void>((resolve) => {
    server.listen(0, "127.0.0.1", resolve);
  });

  try {
    const { port } = server.address() as AddressInfo;
    const hydraUrl = `http://127.0.0.1:${port}`;
    const evalResult = await waitForRevision({
      evalOnly: true,
      hydraUrl,
      jobset: "develop",
      pollMs: 10,
      project: "nixos",
      publicHydraUrl: "https://hydra.aset.love",
      revision: SHA1,
      timeoutMs: 5000,
    });

    assert.equal(evalResult.decision.eval_id, 5);
    assert.deepEqual(evalResult.watch_builds, [
      { id: 88, job: "new-fast" },
      { id: 89, job: "pending-job" },
    ]);

    const watchedOk = await watchBuild({
      buildId: 89,
      hydraUrl,
      pollMs: 10,
      publicHydraUrl: "https://hydra.aset.love",
      timeoutMs: 5000,
    });
    assert.equal(watchedOk.buildStatus, 0);
    assert.equal(watchedOk.durationSeconds, 15);
    assert.equal(watchedOk.log, "step 1 ok\nstep 2 ok\n");
    assert.equal(watchedOk.statusLabel, "succeeded");

    const watchedFailed = await watchBuild({
      buildId: 90,
      hydraUrl,
      pollMs: 10,
      publicHydraUrl: "https://hydra.aset.love",
      timeoutMs: 5000,
    });
    assert.equal(watchedFailed.buildStatus, 2);
    assert.equal(watchedFailed.log, null);
    assert.equal(watchedFailed.statusLabel, "dependency failed");
    assert.deepEqual(watchedFailed.failedSteps, [
      {
        drvPath: "/nix/store/aaaa-broken-dep.drv",
        log: "ERROR: substituteStream failed\n",
        machine: "yitaishi",
        stepNumber: 11,
      },
    ]);
  } finally {
    server.close();
  }
});

const encodeWsTextFrame = (text: string): Buffer => {
  const payload = Buffer.from(text, "utf8");
  const header = Buffer.from(
    payload.length < 126
      ? [0x81, payload.length]
      : [0x81, 126, payload.length >> 8, payload.length & 0xff],
  );
  return Buffer.concat([header, payload]);
};

test("extractRunningSteps parses Hydra running steps HTML and watchBuild streams live logs", async () => {
  const sampleHtml = `
    <h3>Running build steps</h3>
    <table><tbody>
      <tr>
        <td><a class="row-link" href="http://127.0.0.1:24204/build/141/step/700">700</a></td>
        <td>Build of <tt>/nix/store/${"a".repeat(32)}-vimplugin-queries</tt></td>
        <td>3m&nbsp;12s</td>
        <td>yitaishi</td>
        <td class="step-status"><strong>Building</strong> (<a href="/build/141/step/700/log">log</a>)</td>
      </tr>
    </tbody></table>
  `;

  assert.deepEqual(extractRunningSteps(sampleHtml, 141), [
    {
      duration: "3m 12s",
      machine: "yitaishi",
      status: "Building",
      stepNumber: 700,
      target: "vimplugin-queries",
    },
  ]);

  let pollCount = 0;

  const server = createServer((request, response) => {
    if (request.url === "/build/141") {
      if (request.headers.accept === "application/json") {
        pollCount += 1;
        response.writeHead(200, { "Content-Type": "application/json" });
        response.end(
          JSON.stringify(
            makeBuild(141, "nixos-yitaishi", 0, pollCount >= 4 ? 1 : 0),
          ),
        );
      } else {
        response.writeHead(200, { "Content-Type": "text/html" });
        response.end(sampleHtml);
      }

      return;
    }

    response.writeHead(404);
    response.end();
  });

  const sockets = new Set<Socket>();

  server.on("upgrade", (request, socket) => {
    sockets.add(socket as Socket);
    const key = request.headers["sec-websocket-key"] ?? "";
    // eslint-disable-next-line sonarjs/hashing -- RFC 6455 Sec-WebSocket-Accept mandates SHA-1.
    const accept = createHash("sha1")
      .update(`${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`)
      .digest("base64");
    socket.write(
      "HTTP/1.1 101 Switching Protocols\r\n" +
        "Upgrade: websocket\r\n" +
        "Connection: Upgrade\r\n" +
        `Sec-WebSocket-Accept: ${accept}\r\n\r\n`,
    );

    let isSent = false;
    socket.on("data", () => {
      if (isSent) return;
      isSent = true;
      socket.write(
        encodeWsTextFrame(
          JSON.stringify({
            buildId: 141,
            details: "",
            stepId: null,
            success: true,
            type: "logsStart",
          }),
        ),
      );
      socket.write(
        encodeWsTextFrame(
          JSON.stringify({
            buildId: 141,
            line: "live line 1",
            stepId: null,
            type: "logLine",
          }),
        ),
      );
      socket.write(
        encodeWsTextFrame(
          JSON.stringify({ buildId: 141, type: "buildFinished" }),
        ),
      );
      socket.write(Buffer.from([0x88, 0x00]));
      socket.end();
    });
  });

  await new Promise<void>((resolve) => {
    server.listen(0, "127.0.0.1", resolve);
  });

  try {
    const { port } = server.address() as AddressInfo;
    const liveLines: string[] = [];
    const progress: string[] = [];
    const result = await watchBuild({
      buildId: 141,
      hydraUrl: `http://127.0.0.1:${port}`,
      onLogLine: (line) => {
        liveLines.push(line);
      },
      onProgress: (message) => {
        progress.push(message);
      },
      pollMs: 25,
      publicHydraUrl: "https://hydra.aset.love",
      timeoutMs: 5000,
      wsUrl: `ws://127.0.0.1:${port}`,
    });

    assert.equal(result.buildStatus, 0);
    assert.equal(result.streamedLive, true);
    assert.equal(result.log, null);
    assert.deepEqual(liveLines, ["live line 1"]);
    assert.ok(
      progress.some((entry) => entry.includes("watching Hydra build #141")),
    );
  } finally {
    for (const socket of sockets) socket.destroy();
    server.close();
  }
});

const RETRY_FIXTURE_ROUTES: Record<
  string,
  (
    bump: (key: string) => number,
    accept: string | undefined,
    destroySocket: () => void,
    reply: (status: number, body?: string, contentType?: string) => void,
  ) => void
> = {
  "/build/91": (bump, _accept, _destroy, reply) => {
    if (bump("poll91") === 1) {
      reply(502, "bad gateway");
      return;
    }

    reply(
      200,
      JSON.stringify(makeBuild(91, "flaky-poll", 0, 1)),
      "application/json",
    );
  },
  "/build/91/log/raw": (bump, _accept, _destroy, reply) => {
    if (bump("log91") === 1) {
      reply(500, "unavailable");
      return;
    }

    reply(200, "recovered log\n", "text/plain");
  },
  "/build/92": (_bump, _accept, _destroy, reply) => {
    reply(
      200,
      JSON.stringify(makeBuild(92, "build-92", 0, 1)),
      "application/json",
    );
  },
  "/build/92/log/raw": (_bump, _accept, _destroy, reply) => {
    reply(500, "unavailable");
  },
  // Simulates UND_ERR_SOCKET (server closes socket before sending headers).
  "/build/93": (bump, _accept, destroy, reply) => {
    if (bump("poll93") === 1) {
      destroy();
      return;
    }

    reply(
      200,
      JSON.stringify(makeBuild(93, "build-93", 0, 1)),
      "application/json",
    );
  },
  "/build/94": (bump, _accept, _destroy, reply) => {
    bump("poll94");
    reply(404, "missing");
  },
  "/build/95": (bump, _accept, _destroy, reply) => {
    bump("poll95");
    reply(503, "down");
  },
  "/build/96": (bump, accept, _destroy, reply) => {
    bump("poll96");

    if (accept === "application/json") {
      reply(
        200,
        JSON.stringify(makeBuild(96, "failed-no-steps", 2, 1)),
        "application/json",
      );
      return;
    }

    reply(500, "html down");
  },
};

test("watchBuild tolerates transient poll/socket/log errors, degrades on log 500, and fails fast on 404 or exhaustion", async () => {
  const counters: Record<string, number> = {};

  const bump = (key: string): number => {
    const next = (counters[key] ?? 0) + 1;
    counters[key] = next;
    return next;
  };

  const server = createServer((request, response) => {
    const reply = (code: number, body = "", contentType?: string): void => {
      response.writeHead(
        code,
        contentType === undefined ? undefined : { "Content-Type": contentType },
      );
      response.end(body);
    };

    const handler = RETRY_FIXTURE_ROUTES[request.url ?? ""];

    if (handler === undefined) {
      reply(404);
      return;
    }

    handler(
      bump,
      request.headers.accept,
      () => {
        request.socket.destroy();
      },
      reply,
    );
  });

  await new Promise<void>((resolve) => {
    server.listen(0, "127.0.0.1", resolve);
  });

  try {
    const { port } = server.address() as AddressInfo;
    const hydraUrl = `http://127.0.0.1:${port}`;
    const progress91: string[] = [];
    const ok91 = await watchBuild({
      buildId: 91,
      hydraUrl,
      onProgress: (message) => {
        progress91.push(message);
      },
      pollMs: 10,
      timeoutMs: 5000,
    });
    assert.equal(ok91.buildStatus, 0);
    assert.equal(ok91.log, "recovered log\n");
    assert.equal(counters["poll91"], 2);
    assert.equal(counters["log91"], 2);
    assert.ok(progress91.some((entry) => entry.includes("transient error")));

    const progress92: string[] = [];
    const ok92 = await watchBuild({
      buildId: 92,
      hydraUrl,
      onProgress: (message) => {
        progress92.push(message);
      },
      pollMs: 10,
      timeoutMs: 5000,
    });
    assert.equal(ok92.buildStatus, 0);
    assert.equal(ok92.log, null);
    assert.ok(
      progress92.some((entry) =>
        entry.includes("warning: failed to fetch log for build #92"),
      ),
    );

    const ok93 = await watchBuild({
      buildId: 93,
      hydraUrl,
      pollMs: 10,
      timeoutMs: 5000,
    });
    assert.equal(ok93.buildStatus, 0);
    assert.equal(ok93.log, null);
    assert.equal(counters["poll93"], 2);

    await assert.rejects(
      watchBuild({ buildId: 94, hydraUrl, pollMs: 10, timeoutMs: 5000 }),
      /HTTP 404/,
    );
    assert.equal(counters["poll94"], 1);

    await assert.rejects(
      watchBuild({ buildId: 95, hydraUrl, pollMs: 10, timeoutMs: 5000 }),
      /HTTP 503/,
    );
    assert.equal(counters["poll95"], 5);

    const failed96 = await watchBuild({
      buildId: 96,
      hydraUrl,
      pollMs: 10,
      timeoutMs: 5000,
    });
    assert.equal(failed96.buildStatus, 2);
    assert.deepEqual(failed96.failedSteps, []);
    assert.equal(counters["poll96"], 2);
  } finally {
    server.close();
  }
});
