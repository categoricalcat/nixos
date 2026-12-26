import assert from "node:assert/strict";
import { test } from "node:test";

import {
  type EvalJobEntry,
  parseEvalJobsOutput,
  selectUncachedMatrix,
} from "./eval.ts";

const storePath = (char: string, label: string): string =>
  `/nix/store/${char.repeat(32)}-${label}`;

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

  const { manifestJobs, matrix } = selectUncachedMatrix(
    [jobMissingDrv, jobMissingOutput, jobFull],
    valid,
  );
  assert.equal(manifestJobs["job-full"]?.cached, true);
  assert.equal(manifestJobs["job-missing-out"]?.cached, false);
  assert.equal(manifestJobs["job-missing-drv"]?.cached, false);
  assert.deepEqual(matrix, [
    { drvPath: jobMissingDrv.drvPath, job: "job-missing-drv" },
    { drvPath: jobMissingOutput.drvPath, job: "job-missing-out" },
  ]);
});

test("property: selectUncachedMatrix is order-invariant across arbitrary permutations", () => {
  const random = mulberry32(0x20_26_12_26);
  const jobs: EvalJobEntry[] = Array.from({ length: 12 }, (_, index) => {
    const ch = String.fromCodePoint(97 + index);
    return {
      attr: `job-${String(index).padStart(2, "0")}`,
      cacheStatus: index % 2 === 0 ? "local" : "notBuilt",
      drvPath: storePath(ch, `job-${index}.drv`),
      outputs: { out: storePath(ch, `job-${index}`) },
    };
  });
  const valid = new Set(
    jobs
      .filter((_, index) => index % 3 === 0)
      .flatMap((job) => [job.drvPath, ...Object.values(job.outputs)]),
  );
  const baseline = selectUncachedMatrix(jobs, valid);

  for (let trial = 0; trial < 50; trial += 1) {
    assert.deepEqual(
      selectUncachedMatrix(shuffle(jobs, random), valid),
      baseline,
    );
  }
});
