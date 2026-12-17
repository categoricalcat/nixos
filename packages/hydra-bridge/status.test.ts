import type { AddressInfo } from "node:net";

import assert from "node:assert/strict";
import { createServer } from "node:http";
import { test } from "node:test";

import type { HydraBuild, HydraEvaluation } from "./hydra.ts";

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
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(JSON.stringify(makeBuild(90, "broken-dep", 2, 1)));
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
  } finally {
    server.close();
  }
});
