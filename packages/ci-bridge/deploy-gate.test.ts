import assert from "node:assert/strict";
import { test } from "node:test";

import { type LedgerJobRecord, type LedgerRunRecord } from "./common.ts";
import {
  cacheFailureReason,
  type CacheVerifyResult,
  decideDeploy,
  type ExpectedHostPaths,
} from "./deploy-gate.ts";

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

const makeHostJobs = (
  host: string,
  expected: ExpectedHostPaths,
  status: "failed" | "missing" | "ok" = "ok",
): Record<string, LedgerJobRecord> => ({
  [`deploy-${host}`]: {
    drvPath: expected.wrapperDrvPath,
    outputs: { out: expected.wrapperOutPath },
    status,
  },
  [`nixos-${host}`]: {
    drvPath: expected.systemDrvPath,
    outputs: { out: expected.systemOutPath },
    status,
  },
});

const makeCheckJob = (
  job: string,
  status: "failed" | "missing" | "ok" = "ok",
  prefix = "f",
): Record<string, LedgerJobRecord> => ({
  [job]: {
    drvPath: storePath(prefix, `check-${job}.drv`),
    outputs: { out: storePath(prefix, `check-${job}`) },
    status,
  },
});

const makeRun = (
  runId: string,
  revision: string,
  jobs: Record<string, LedgerJobRecord>,
  branch = "develop",
  finishedAt = "2026-12-26T12:00:00.000Z",
): LedgerRunRecord => ({
  allChecksGreen: true,
  branch,
  finishedAt,
  jobs,
  repository: "yi/nixos",
  revision,
  runId,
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

  const runs = [
    makeRun("run-10", SHA1, {
      ...makeHostJobs("yifuwuqi", expected),
      ...makeCheckJob("contracts"),
    }),
  ];

  const cacheByHost = verified(["yifuwuqi"]);

  const wrongSha = decideDeploy({
    cacheByHost,
    expectedByHost: { yifuwuqi: expected },
    hosts: ["yifuwuqi"],
    repository: "yi/nixos",
    revision: SHA2,
    runs,
  });

  assert.equal(wrongSha.hosts["yifuwuqi"]?.ok, false);
  assert.equal(wrongSha.hosts["yifuwuqi"]?.runId, null);

  const wrongRepository = decideDeploy({
    cacheByHost,
    expectedByHost: { yifuwuqi: expected },
    hosts: ["yifuwuqi"],
    repository: "other/nixos",
    revision: SHA1,
    runs,
  });

  assert.equal(wrongRepository.hosts["yifuwuqi"]?.ok, false);
});

test("mixed host success isolates failed, missing-wrapper, and partial-cache hosts", () => {
  const expGood = makeExpected("yitaishi", "a");
  const expPartial = makeExpected("yirukou", "b");
  const expFailed = makeExpected("yixiaoqing", "c");
  const expMissingWrapper = makeExpected("yifuwuqi", "d");
  const missingDependency = storePath("0", "missing-dep");

  const run = makeRun("run-42", SHA1, {
    ...makeHostJobs("yitaishi", expGood),
    ...makeHostJobs("yirukou", expPartial),
    ...makeHostJobs("yixiaoqing", expFailed, "failed"),
    "nixos-yifuwuqi": {
      drvPath: expMissingWrapper.systemDrvPath,
      outputs: { out: expMissingWrapper.systemOutPath },
      status: "ok",
    },
    ...makeCheckJob("contracts"),
  });

  const decision = decideDeploy({
    cacheByHost: {
      ...verified(["yitaishi", "yixiaoqing", "yifuwuqi"]),
      yirukou: {
        ok: false,
        reason: `missing cached narinfo for ${missingDependency}`,
      },
    },
    expectedByHost: {
      yifuwuqi: expMissingWrapper,
      yirukou: expPartial,
      yitaishi: expGood,
      yixiaoqing: expFailed,
    },
    hosts: ["yitaishi", "yirukou", "yixiaoqing", "yifuwuqi"],
    repository: "yi/nixos",
    revision: SHA1,
    runs: [run],
  });

  assert.equal(decision.hosts["yitaishi"]?.ok, true);
  assert.equal(decision.hosts["yitaishi"]?.toplevel, expGood.systemOutPath);
  assert.equal(decision.hosts["yitaishi"]?.wrapper, expGood.wrapperOutPath);
  assert.equal(decision.hosts["yitaishi"]?.runId, "run-42");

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
    /missing CI job deploy-yifuwuqi/,
  );
});

test("check gate enforces non-empty, failed, missing, and multi-run check parity", () => {
  const expected = makeExpected("yifuwuqi", "a");

  const runDecision = (
    runs: readonly LedgerRunRecord[],
    expectedChecks?: string[],
  ) =>
    decideDeploy({
      cacheByHost: verified(["yifuwuqi"]),
      expectedByHost: { yifuwuqi: expected },
      ...(expectedChecks !== undefined && { expectedChecks }),
      hosts: ["yifuwuqi"],
      repository: "yi/nixos",
      revision: SHA1,
      runs,
    }).hosts["yifuwuqi"];

  // No vacuous pass when run has zero non-host check jobs.
  const noChecks = runDecision([
    makeRun("r1", SHA1, makeHostJobs("yifuwuqi", expected)),
  ]);

  assert.equal(noChecks?.ok, false);
  assert.match(noChecks?.reason ?? "", /no CI check jobs present/);

  // Missing expected check blocks deploy.
  const missingExpected = runDecision(
    [
      makeRun("r1", SHA1, {
        ...makeHostJobs("yifuwuqi", expected),
        ...makeCheckJob("contracts"),
      }),
    ],
    ["contracts", "treefmt"],
  );

  assert.equal(missingExpected?.ok, false);
  assert.match(
    missingExpected?.reason ?? "",
    /missing CI check treefmt in run r1/,
  );

  // Failed check blocks deploy.
  const failed = runDecision([
    makeRun("r1", SHA1, {
      ...makeHostJobs("yifuwuqi", expected),
      ...makeCheckJob("contracts", "failed"),
    }),
  ]);

  assert.equal(failed?.ok, false);
  assert.equal(failed?.runId, "r1");
  assert.match(failed?.reason ?? "", /CI check contracts failed/);

  // Missing status check blocks deploy.
  const missing = runDecision([
    makeRun("r1", SHA1, {
      ...makeHostJobs("yifuwuqi", expected),
      ...makeCheckJob("treefmt", "missing"),
    }),
  ]);

  assert.equal(missing?.ok, false);
  assert.match(missing?.reason ?? "", /missing CI check treefmt in run r1/);

  // Two matching runs disagreeing on a check derivation fail as ambiguous.
  const disagreed = runDecision([
    makeRun(
      "r1",
      SHA1,
      {
        ...makeHostJobs("yifuwuqi", expected),
        ...makeCheckJob("contracts", "ok", "c"),
      },
      "develop",
      "2026-12-26T12:00:00.000Z",
    ),
    makeRun(
      "r2",
      SHA1,
      {
        ...makeHostJobs("yifuwuqi", expected),
        ...makeCheckJob("contracts", "ok", "d"),
      },
      "main",
      "2026-12-26T13:00:00.000Z",
    ),
  ]);

  assert.equal(disagreed?.ok, false);
  assert.match(disagreed?.reason ?? "", /ambiguous CI check contracts/);

  // Matching passing checks allow deploy.
  const ok = runDecision(
    [
      makeRun("r1", SHA1, {
        ...makeHostJobs("yifuwuqi", expected),
        ...makeCheckJob("contracts", "ok"),
      }),
    ],
    ["contracts"],
  );

  assert.equal(ok?.ok, true);
});

test("ambiguous runs disagreeing on a host block that host", () => {
  const expected = makeExpected("yifuwuqi", "a");

  const decision = decideDeploy({
    cacheByHost: verified(["yifuwuqi"]),
    expectedByHost: { yifuwuqi: expected },
    hosts: ["yifuwuqi"],
    repository: "yi/nixos",
    revision: SHA1,
    runs: [
      makeRun(
        "r1",
        SHA1,
        {
          ...makeHostJobs("yifuwuqi", expected, "failed"),
          ...makeCheckJob("contracts"),
        },
        "develop",
        "2026-12-26T12:00:00.000Z",
      ),
      makeRun(
        "r2",
        SHA1,
        {
          ...makeHostJobs("yifuwuqi", expected, "ok"),
          ...makeCheckJob("contracts"),
        },
        "main",
        "2026-12-26T13:00:00.000Z",
      ),
    ],
  });

  assert.equal(decision.hosts["yifuwuqi"]?.ok, false);
  assert.match(decision.hosts["yifuwuqi"]?.reason ?? "", /ambiguous/);
});

test("property: replaying ledger runs in any order with duplicates yields identical deploy decisions", () => {
  const random = mulberry32(0x20_26_12_18);
  const expA = makeExpected("yitaishi", "a");
  const expB = makeExpected("yifuwuqi", "b");

  const combinedJobs: Record<string, LedgerJobRecord> = {
    ...makeHostJobs("yitaishi", expA, "ok"),
    ...makeHostJobs("yifuwuqi", expB, "failed"),
    ...makeCheckJob("contracts", "ok", "c"),
    ...makeCheckJob("treefmt", "ok", "d"),
  };

  const run1 = makeRun(
    "r10",
    SHA1,
    combinedJobs,
    "develop",
    "2026-12-26T12:00:00.000Z",
  );

  const run2 = makeRun(
    "r12",
    SHA1,
    combinedJobs,
    "main",
    "2026-12-26T13:00:00.000Z",
  );

  const runOther = makeRun(
    "r13",
    SHA2,
    { ...makeHostJobs("yitaishi", expA, "ok"), ...makeCheckJob("contracts") },
    "develop",
    "2026-12-26T14:00:00.000Z",
  );

  const baseInput = {
    cacheByHost: verified(["yitaishi", "yifuwuqi"]),
    expectedByHost: { yifuwuqi: expB, yitaishi: expA },
    expectedChecks: ["contracts", "treefmt"],
    hosts: ["yitaishi", "yifuwuqi"],
    repository: "yi/nixos",
    revision: SHA1,
    runs: [run1, run2, runOther],
  };

  const baseline = decideDeploy(baseInput);
  assert.equal(baseline.hosts["yitaishi"]?.ok, true);
  assert.equal(baseline.hosts["yifuwuqi"]?.ok, false);

  for (let index = 0; index < 100; index += 1) {
    const replayed = decideDeploy({
      ...baseInput,
      runs: shuffle([run1, run2, runOther, run1, run2], random),
    });

    assert.deepEqual(replayed, baseline);
  }
});
