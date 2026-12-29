import assert from "node:assert/strict";
import { test } from "node:test";

import {
  type EvalJobEntry,
  parseEvalJobsOutput,
  selectUncachedMatrix,
} from "./eval.ts";

const storePath = (char: string, label: string): string =>
  `/nix/store/${char.repeat(32)}-${label}`;

const makeJob = (
  attribute: string,
  char: string,
  cacheStatus: EvalJobEntry["cacheStatus"] = "notBuilt",
): EvalJobEntry => ({
  attr: attribute,
  cacheStatus,
  drvPath: storePath(char, `${attribute}.drv`),
  outputs: { out: storePath(char, attribute) },
});

const jobPaths = (job: EvalJobEntry): string[] => [
  job.drvPath,
  ...Object.values(job.outputs),
];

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

test("parseEvalJobsOutput separates jobs and eval errors and rejects duplicates", () => {
  const ndjson = [
    JSON.stringify({
      attr: "contracts",
      cacheStatus: "local",
      drvPath: storePath("a", "contracts.drv"),
      outputs: { out: storePath("a", "contracts") },
    }),
    JSON.stringify({
      attr: "broken-job",
      error: "evaluation error: undefined variable",
    }),
    JSON.stringify({
      attr: "nixos-yifuwuqi",
      cacheStatus: "cached",
      drvPath: storePath("b", "nixos-yifuwuqi.drv"),
      outputs: {
        dev: storePath("c", "nixos-yifuwuqi-dev"),
        out: storePath("b", "nixos-yifuwuqi"),
      },
    }),
  ].join("\n");

  const parsed = parseEvalJobsOutput(ndjson);
  assert.equal(parsed.errors.length, 1);
  assert.equal(parsed.errors[0]?.attr, "broken-job");
  assert.equal(parsed.jobs.length, 2);
  assert.equal(parsed.jobs[0]?.cacheStatus, "local");
  assert.equal(parsed.jobs[1]?.cacheStatus, "cached");

  assert.throws(
    () => parseEvalJobsOutput(`${ndjson}\n${ndjson.split("\n", 1)[0] ?? ""}`),
    /duplicate nix-eval-jobs attribute/,
  );
});

test("selectUncachedMatrix requires drvPath AND every output to be locally valid", () => {
  const jobFull: EvalJobEntry = {
    attr: "job-full",
    cacheStatus: "local",
    drvPath: storePath("a", "full.drv"),
    outputs: {
      dev: storePath("b", "full-dev"),
      out: storePath("a", "full"),
    },
  };

  const jobMissingOutput: EvalJobEntry = {
    attr: "job-missing-out",
    cacheStatus: "cached",
    drvPath: storePath("c", "miss.drv"),
    outputs: {
      dev: storePath("d", "miss-dev"),
      out: storePath("c", "miss"),
    },
  };

  const jobMissingDrv: EvalJobEntry = {
    attr: "job-missing-drv",
    cacheStatus: "local",
    drvPath: storePath("e", "nodrv.drv"),
    outputs: { out: storePath("e", "nodrv") },
  };

  const valid = new Set([
    jobFull.drvPath,
    jobFull.outputs["dev"] ?? "",
    jobFull.outputs["out"] ?? "",
    // jobMissingOutput.outputs.dev intentionally absent
    jobMissingDrv.outputs["out"] ?? "",
    jobMissingOutput.drvPath,
    jobMissingOutput.outputs["out"] ?? "",
    // jobMissingDrv.drvPath intentionally absent
  ]);

  const { manifestJobs, matrix, uncachedCount } = selectUncachedMatrix(
    [jobMissingDrv, jobMissingOutput, jobFull],
    valid,
  );

  assert.equal(uncachedCount, 2);
  assert.equal(manifestJobs["job-full"]?.cached, true);
  assert.equal(manifestJobs["job-missing-out"]?.cached, false);
  assert.equal(manifestJobs["job-missing-drv"]?.cached, false);
  assert.deepEqual(matrix, [
    { drvPath: jobMissingDrv.drvPath, job: "job-missing-drv" },
    { drvPath: jobMissingOutput.drvPath, job: "job-missing-out" },
  ]);
});

test("selectUncachedMatrix pairs uncached deploy wrappers onto nixos jobs and keeps standalone cases", () => {
  const nixosYifuwuqi = makeJob("nixos-yifuwuqi", "a");
  const deployYifuwuqi = makeJob("deploy-yifuwuqi", "b");
  const nixosYirukou = makeJob("nixos-yirukou", "c", "local");
  const deployYirukou = makeJob("deploy-yirukou", "d");
  const nixosYitaishi = makeJob("nixos-yitaishi", "e");
  const deployYitaishi = makeJob("deploy-yitaishi", "f", "local");
  const nixosYixiaoqing = makeJob("nixos-yixiaoqing", "g", "local");
  const deployYixiaoqing = makeJob("deploy-yixiaoqing", "h", "local");
  const nixosYichuang = makeJob("nixos-yichuang", "i");
  const emptyNixos = makeJob("nixos-", "j");
  const emptyDeploy = makeJob("deploy-", "k");

  const valid = new Set([
    ...jobPaths(nixosYirukou),
    ...jobPaths(deployYitaishi),
    ...jobPaths(nixosYixiaoqing),
    ...jobPaths(deployYixiaoqing),
  ]);

  const { manifestJobs, matrix, uncachedCount } = selectUncachedMatrix(
    [
      deployYifuwuqi,
      deployYirukou,
      deployYitaishi,
      deployYixiaoqing,
      emptyDeploy,
      emptyNixos,
      nixosYichuang,
      nixosYifuwuqi,
      nixosYirukou,
      nixosYitaishi,
      nixosYixiaoqing,
    ],
    valid,
  );

  // 7 uncached jobs collapse into 6 matrix items (deploy-yifuwuqi rides on nixos-yifuwuqi).
  assert.equal(uncachedCount, 7);
  assert.equal(manifestJobs["nixos-yifuwuqi"]?.after, "deploy-yifuwuqi");
  assert.equal("after" in (manifestJobs["nixos-yirukou"] ?? {}), false);
  assert.equal("after" in (manifestJobs["nixos-yitaishi"] ?? {}), false);
  assert.equal("after" in (manifestJobs["nixos-yichuang"] ?? {}), false);
  assert.equal("after" in (manifestJobs["nixos-"] ?? {}), false);
  assert.deepEqual(matrix, [
    { drvPath: emptyDeploy.drvPath, job: "deploy-" },
    { drvPath: deployYirukou.drvPath, job: "deploy-yirukou" },
    { drvPath: emptyNixos.drvPath, job: "nixos-" },
    { drvPath: nixosYichuang.drvPath, job: "nixos-yichuang" },
    {
      after: { drvPath: deployYifuwuqi.drvPath, job: "deploy-yifuwuqi" },
      drvPath: nixosYifuwuqi.drvPath,
      job: "nixos-yifuwuqi",
    },
    { drvPath: nixosYitaishi.drvPath, job: "nixos-yitaishi" },
  ]);
});

const shouldCacheForTrial = (
  job: EvalJobEntry,
  trial: number,
  random: () => number,
): boolean => {
  if (trial === 0) return false;
  if (trial === 1) return true;
  if (trial === 2) return job.attr.startsWith("nixos-");
  if (trial === 3) return job.attr.startsWith("deploy-");

  return random() < 0.45;
};

const assertMatrixInvariants = (
  jobs: readonly EvalJobEntry[],
  valid: ReadonlySet<string>,
  result: ReturnType<typeof selectUncachedMatrix>,
): void => {
  const { manifestJobs, matrix, uncachedCount } = result;

  const cachedCount = Object.values(manifestJobs).filter(
    (entry) => entry.cached,
  ).length;

  assert.equal(cachedCount + uncachedCount, jobs.length);
  assert.ok(matrix.length <= uncachedCount);

  const expectedUncached = new Set(
    Object.entries(manifestJobs)
      .filter(([, entry]) => !entry.cached)
      .map(([name]) => name),
  );

  const flattened = matrix.flatMap((item) =>
    item.after === undefined ? [item.job] : [item.job, item.after.job],
  );

  assert.equal(flattened.length, uncachedCount);
  assert.equal(new Set(flattened).size, uncachedCount);
  assert.deepEqual(new Set(flattened), expectedUncached);

  const topLevelJobs = new Set(matrix.map((item) => item.job));

  for (const item of matrix) {
    const manifestEntry = manifestJobs[item.job];
    assert.ok(manifestEntry !== undefined);

    if (item.after === undefined) {
      assert.equal("after" in item, false);
      assert.equal("after" in manifestEntry, false);
      continue;
    }

    assert.ok(item.job.startsWith("nixos-"));
    const host = item.job.slice("nixos-".length);
    assert.notEqual(host, "");
    assert.equal(item.after.job, `deploy-${host}`);
    assert.equal(manifestEntry.after, item.after.job);
    assert.equal(item.after.drvPath, manifestJobs[item.after.job]?.drvPath);
    assert.equal(topLevelJobs.has(item.after.job), false);
  }

  for (const name of expectedUncached) {
    if (!name.startsWith("deploy-")) continue;
    const host = name.slice("deploy-".length);
    if (host === "") continue;
    assert.equal(
      topLevelJobs.has(name),
      !expectedUncached.has(`nixos-${host}`),
    );
  }

  // Replay idempotence: once every scheduled job and companion becomes valid,
  // re-evaluating produces an empty matrix.
  const jobsByName = new Map(jobs.map((job) => [job.attr, job]));

  const builtPaths = flattened.flatMap((name) => {
    const job = jobsByName.get(name);
    return job === undefined ? [] : jobPaths(job);
  });

  const replay = selectUncachedMatrix(jobs, new Set([...valid, ...builtPaths]));
  assert.equal(replay.uncachedCount, 0);
  assert.deepEqual(replay.matrix, []);
};

test("property: selectUncachedMatrix is order-invariant and preserves pairing, count, and replay invariants", () => {
  const random = mulberry32(0x20_26_12_26);

  const attributes = [
    "job-00",
    "job-01",
    "job-02",
    "job-03",
    "nixos-h0",
    "deploy-h0",
    "nixos-h1",
    "deploy-h1",
    "nixos-h2",
    "deploy-h2",
    "nixos-h3",
    "deploy-h3",
    "nixos-only0",
    "nixos-only1",
    "deploy-orphan",
    "nixos-",
    "deploy-",
  ];

  const alphabet = "0123456789abcdefg";

  const jobs = attributes.map((attribute, index) =>
    makeJob(attribute, alphabet[index] ?? "z"),
  );

  for (let trial = 0; trial < 100; trial += 1) {
    const valid = new Set(
      jobs
        .filter((job) => shouldCacheForTrial(job, trial, random))
        .flatMap((job) => jobPaths(job)),
    );

    const baseline = selectUncachedMatrix(jobs, valid);
    assertMatrixInvariants(jobs, valid, baseline);
    assert.deepEqual(
      selectUncachedMatrix(shuffle(jobs, random), valid),
      baseline,
    );
  }
});
