import assert from "node:assert/strict";
import { test } from "node:test";

import {
  cacheFailureReason,
  type CacheVerifyResult,
  decideDeploy,
  type ExpectedHostPaths,
  parseFlakeRepository,
} from "./deploy-gate.ts";
import { type HydraBuild, type HydraEvaluation } from "./hydra.ts";

const SHA1 = "1".repeat(40);
const SHA2 = "2".repeat(40);

const storePath = (char: string, label: string): string =>
  `/nix/store/${char.repeat(32)}-${label}`;

const makeExpected = (host: string, prefix: string): ExpectedHostPaths => ({
  systemDrvPath: storePath(prefix, `nixos-${host}.drv`),
  systemOutPath: storePath(prefix, `nixos-${host}`),
  wrapperDrvPath: storePath(prefix, `deploy-${host}.drv`),
  wrapperOutPath: storePath(prefix, `deploy-${host}`),
});

const makeHostBuilds = (
  host: string,
  expected: ExpectedHostPaths,
  startId: number,
  status = 0,
): HydraBuild[] => [
  {
    buildoutputs: { out: { path: expected.systemOutPath } },
    buildstatus: status,
    drvpath: expected.systemDrvPath,
    finished: 1,
    id: startId,
    job: `nixos-${host}`,
  },
  {
    buildoutputs: { out: { path: expected.wrapperOutPath } },
    buildstatus: status,
    drvpath: expected.wrapperDrvPath,
    finished: 1,
    id: startId + 1,
    job: `deploy-${host}`,
  },
];

const makeCheckBuild = (
  job: string,
  id: number,
  status: null | number = 0,
  finished = 1,
  prefix = "f",
): HydraBuild => ({
  buildoutputs: { out: { path: storePath(prefix, `check-${job}`) } },
  buildstatus: status,
  drvpath: storePath(prefix, `check-${job}.drv`),
  finished,
  id,
  job,
});

const verified = (
  hosts: readonly string[],
): Record<string, CacheVerifyResult> =>
  Object.fromEntries(hosts.map((host) => [host, { ok: true, reason: null }]));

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

test("parseFlakeRepository normalizes .git suffix and slashes", () => {
  assert.equal(
    parseFlakeRepository(
      `git+http://127.0.0.1:24200/yi/nixos.git?ref=develop&rev=${SHA1}`,
    ),
    "yi/nixos",
  );
  assert.equal(
    parseFlakeRepository(`git+https://forgejo.aset.love/yi/nixos?rev=${SHA1}`),
    "yi/nixos",
  );
  assert.equal(parseFlakeRepository("not-a-url"), null);
});

test("cacheFailureReason maps nix store verify failures", () => {
  const path = "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-dep";
  assert.equal(
    cacheFailureReason(`path '${path}' is untrusted\n`, 2),
    `invalid or untrusted signature for ${path}`,
  );
  assert.equal(
    cacheFailureReason(`error: path '${path}' is not valid\n`, 1),
    `missing cached narinfo for ${path}`,
  );
  assert.equal(
    cacheFailureReason("error: key is corrupt\n", 1),
    "no valid trusted public keys configured",
  );
  assert.equal(
    cacheFailureReason("error: something else\n", 4),
    "error: something else",
  );
  assert.equal(cacheFailureReason("", 4), "cache verification failed (exit 4)");
});

test("wrong SHA with identical outputs and wrong repository both fail closed", () => {
  const expected = makeExpected("yifuwuqi", "a");
  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 10 },
  ];
  const buildsByEvaluation = new Map<number, HydraBuild[]>([
    [10, makeHostBuilds("yifuwuqi", expected, 1)],
  ]);
  const cacheByHost = verified(["yifuwuqi"]);

  const wrongSha = decideDeploy({
    buildsByEvaluation,
    cacheByHost,
    evaluations,
    expectedByHost: { yifuwuqi: expected },
    hosts: ["yifuwuqi"],
    repository: "yi/nixos",
    revision: SHA2,
  });
  assert.equal(wrongSha.hosts["yifuwuqi"]?.ok, false);
  assert.equal(wrongSha.hosts["yifuwuqi"]?.evalId, null);

  const wrongRepository = decideDeploy({
    buildsByEvaluation,
    cacheByHost,
    evaluations,
    expectedByHost: { yifuwuqi: expected },
    hosts: ["yifuwuqi"],
    repository: "other/nixos",
    revision: SHA1,
  });
  assert.equal(wrongRepository.hosts["yifuwuqi"]?.ok, false);
});

test("mixed host success isolates failed, missing-wrapper, and partial-cache hosts", () => {
  const expGood = makeExpected("yitaishi", "a");
  const expPartial = makeExpected("yirukou", "b");
  const expFailed = makeExpected("yixiaoqing", "c");
  const expMissingWrapper = makeExpected("yifuwuqi", "d");
  const missingDependency = storePath("0", "missing-dep");

  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 42 },
  ];
  const [missingWrapperSystem] = makeHostBuilds(
    "yifuwuqi",
    expMissingWrapper,
    30,
  );
  const allBuilds: HydraBuild[] = [
    ...makeHostBuilds("yitaishi", expGood, 1),
    ...makeHostBuilds("yirukou", expPartial, 10),
    ...makeHostBuilds("yixiaoqing", expFailed, 20, 1),
    ...(missingWrapperSystem === undefined ? [] : [missingWrapperSystem]),
    makeCheckBuild("contracts", 40),
  ];

  const decision = decideDeploy({
    buildsByEvaluation: new Map([[42, allBuilds]]),
    cacheByHost: {
      ...verified(["yitaishi", "yixiaoqing", "yifuwuqi"]),
      yirukou: {
        ok: false,
        reason: `missing cached narinfo for ${missingDependency}`,
      },
    },
    evaluations,
    expectedByHost: {
      yifuwuqi: expMissingWrapper,
      yirukou: expPartial,
      yitaishi: expGood,
      yixiaoqing: expFailed,
    },
    hosts: ["yitaishi", "yirukou", "yixiaoqing", "yifuwuqi"],
    repository: "yi/nixos",
    revision: SHA1,
  });

  assert.equal(decision.hosts["yitaishi"]?.ok, true);
  assert.equal(decision.hosts["yitaishi"]?.toplevel, expGood.systemOutPath);
  assert.equal(decision.hosts["yitaishi"]?.wrapper, expGood.wrapperOutPath);

  assert.equal(decision.hosts["yirukou"]?.ok, false);
  assert.match(
    decision.hosts["yirukou"]?.reason ?? "",
    /missing cached narinfo/,
  );

  assert.equal(decision.hosts["yixiaoqing"]?.ok, false);
  assert.match(decision.hosts["yixiaoqing"]?.reason ?? "", /failed/);

  assert.equal(decision.hosts["yifuwuqi"]?.ok, false);
  assert.match(
    decision.hosts["yifuwuqi"]?.reason ?? "",
    /missing Hydra job deploy-yifuwuqi/,
  );
});

test("check gate enforces non-empty, pending, failed, conflicting, missing, and multi-eval check parity", () => {
  const expected = makeExpected("yifuwuqi", "a");
  const eval10: HydraEvaluation = {
    flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`,
    id: 10,
  };
  const eval11: HydraEvaluation = {
    flake: `git+http://127.0.0.1:24200/yi/nixos?ref=main&rev=${SHA1}`,
    id: 11,
  };
  const run = (
    buildsByEvaluation: Map<number, HydraBuild[]>,
    evaluations: HydraEvaluation[] = [eval10],
    expectedChecks?: string[],
  ) =>
    decideDeploy({
      buildsByEvaluation,
      cacheByHost: verified(["yifuwuqi"]),
      evaluations,
      expectedByHost: { yifuwuqi: expected },
      ...(expectedChecks !== undefined && { expectedChecks }),
      hosts: ["yifuwuqi"],
      repository: "yi/nixos",
      revision: SHA1,
    }).hosts["yifuwuqi"];

  // No vacuous pass when an evaluation has zero non-host check jobs.
  const noChecks = run(
    new Map([[10, makeHostBuilds("yifuwuqi", expected, 1)]]),
  );
  assert.equal(noChecks?.ok, false);
  assert.match(noChecks?.reason ?? "", /no Hydra check jobs present/);

  // Missing expected check blocks deploy.
  const missingExpected = run(
    new Map([
      [
        10,
        [
          ...makeHostBuilds("yifuwuqi", expected, 1),
          makeCheckBuild("contracts", 90),
        ],
      ],
    ]),
    [eval10],
    ["contracts", "treefmt"],
  );
  assert.equal(missingExpected?.ok, false);
  assert.match(
    missingExpected?.reason ?? "",
    /missing Hydra check treefmt in eval 10/,
  );

  // Failed check (non-zero or null status) blocks deploy.
  const failed = run(
    new Map([
      [
        10,
        [
          ...makeHostBuilds("yifuwuqi", expected, 1),
          makeCheckBuild("contracts", 99, 1),
        ],
      ],
    ]),
  );
  assert.equal(failed?.ok, false);
  assert.equal(failed?.evalId, 10);
  assert.match(failed?.reason ?? "", /check contracts failed \(status 1\)/);

  const nullStatus = run(
    new Map([
      [
        10,
        [
          ...makeHostBuilds("yifuwuqi", expected, 1),
          makeCheckBuild("contracts", 99, null),
        ],
      ],
    ]),
  );
  assert.equal(nullStatus?.ok, false);
  assert.match(
    nullStatus?.reason ?? "",
    /check contracts failed \(status null\)/,
  );

  // Pending check blocks deploy.
  const pending = run(
    new Map([
      [
        10,
        [
          ...makeHostBuilds("yifuwuqi", expected, 1),
          makeCheckBuild("treefmt", 98, 0, 0),
        ],
      ],
    ]),
  );
  assert.equal(pending?.ok, false);
  assert.match(pending?.reason ?? "", /Hydra check treefmt is still pending/);

  // Conflicting check builds in one evaluation block deploy.
  const conflicting = run(
    new Map([
      [
        10,
        [
          ...makeHostBuilds("yifuwuqi", expected, 1),
          makeCheckBuild("contracts", 90, 0, 1, "c"),
          makeCheckBuild("contracts", 91, 1, 1, "d"),
        ],
      ],
    ]),
  );
  assert.equal(conflicting?.ok, false);
  assert.equal(conflicting?.evalId, 10);
  assert.match(
    conflicting?.reason ?? "",
    /conflicting Hydra check contracts in eval 10/,
  );

  // Failure in a secondary matching evaluation attributes that evalId.
  const secondEvalFailed = run(
    new Map([
      [
        10,
        [
          ...makeHostBuilds("yifuwuqi", expected, 1),
          makeCheckBuild("contracts", 91, 2),
        ],
      ],
      [
        11,
        [
          ...makeHostBuilds("yifuwuqi", expected, 1),
          makeCheckBuild("contracts", 90, 0),
        ],
      ],
    ]),
    [eval10, eval11],
  );
  assert.equal(secondEvalFailed?.ok, false);
  assert.equal(secondEvalFailed?.evalId, 10);
  assert.match(
    secondEvalFailed?.reason ?? "",
    /check contracts failed \(status 2\)/,
  );

  // Two matching evaluations disagreeing on a check derivation fail as ambiguous.
  const disagreed = run(
    new Map([
      [
        10,
        [
          ...makeHostBuilds("yifuwuqi", expected, 1),
          makeCheckBuild("contracts", 91, 0, 1, "d"),
        ],
      ],
      [
        11,
        [
          ...makeHostBuilds("yifuwuqi", expected, 1),
          makeCheckBuild("contracts", 90, 0, 1, "c"),
        ],
      ],
    ]),
    [eval10, eval11],
  );
  assert.equal(disagreed?.ok, false);
  assert.match(disagreed?.reason ?? "", /ambiguous Hydra check contracts/);

  // Matching passing checks allow deploy.
  const ok = run(
    new Map([
      [
        10,
        [
          ...makeHostBuilds("yifuwuqi", expected, 1),
          makeCheckBuild("contracts", 90, 0),
        ],
      ],
    ]),
    [eval10],
    ["contracts"],
  );
  assert.equal(ok?.ok, true);
});

test("ambiguous evaluations disagreeing on a host block that host", () => {
  const expected = makeExpected("yifuwuqi", "a");
  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 10 },
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 11 },
  ];
  const buildsByEvaluation = new Map<number, HydraBuild[]>([
    [10, makeHostBuilds("yifuwuqi", expected, 1, 1)],
    [11, makeHostBuilds("yifuwuqi", expected, 3, 0)],
  ]);

  const decision = decideDeploy({
    buildsByEvaluation,
    cacheByHost: verified(["yifuwuqi"]),
    evaluations,
    expectedByHost: { yifuwuqi: expected },
    hosts: ["yifuwuqi"],
    repository: "yi/nixos",
    revision: SHA1,
  });
  assert.equal(decision.hosts["yifuwuqi"]?.ok, false);
  assert.match(decision.hosts["yifuwuqi"]?.reason ?? "", /ambiguous/);
});

test("property: replaying API fixtures in any order with duplicates yields identical deploy decisions", () => {
  const random = mulberry32(0x20_26_12_18);
  const expA = makeExpected("yitaishi", "a");
  const expB = makeExpected("yifuwuqi", "b");
  const evaluation1: HydraEvaluation = {
    flake: `git+http://127.0.0.1:24200/yi/nixos?ref=develop&rev=${SHA1}`,
    id: 10,
  };
  const evaluation2: HydraEvaluation = {
    flake: `git+http://127.0.0.1:24200/yi/nixos?ref=main&rev=${SHA1}`,
    id: 12,
  };
  const evaluationOther: HydraEvaluation = {
    flake: `git+http://127.0.0.1:24200/yi/nixos?ref=develop&rev=${SHA2}`,
    id: 13,
  };
  const buildsA = makeHostBuilds("yitaishi", expA, 1, 0);
  const buildsB = makeHostBuilds("yifuwuqi", expB, 3, 1);
  const checkBuilds = [
    makeCheckBuild("contracts", 50, 0, 1, "c"),
    makeCheckBuild("treefmt", 51, 0, 1, "d"),
  ];
  const combined = [...buildsA, ...buildsB, ...checkBuilds];
  const baseInput = {
    buildsByEvaluation: new Map<number, HydraBuild[]>([
      [10, combined],
      [12, combined],
      [13, makeHostBuilds("yitaishi", expA, 9, 0)],
    ]),
    cacheByHost: verified(["yitaishi", "yifuwuqi"]),
    evaluations: [evaluation1, evaluation2, evaluationOther],
    expectedByHost: { yifuwuqi: expB, yitaishi: expA },
    expectedChecks: ["contracts", "treefmt"],
    hosts: ["yitaishi", "yifuwuqi"],
    repository: "yi/nixos",
    revision: SHA1,
  };
  const baseline = decideDeploy(baseInput);
  assert.equal(baseline.hosts["yitaishi"]?.ok, true);
  assert.equal(baseline.hosts["yifuwuqi"]?.ok, false);

  for (let index = 0; index < 100; index += 1) {
    const replayed = decideDeploy({
      ...baseInput,
      buildsByEvaluation: new Map<number, HydraBuild[]>([
        [10, shuffle([...combined, ...combined], random)],
        [12, shuffle([...combined, ...combined], random)],
        [13, makeHostBuilds("yitaishi", expA, 9, 0)],
      ]),
      evaluations: shuffle(
        [evaluation1, evaluation2, evaluationOther, evaluation1, evaluation2],
        random,
      ),
    });
    assert.deepEqual(replayed, baseline);
  }
});
