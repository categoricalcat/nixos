import assert from "node:assert/strict";
import {
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { test } from "node:test";

import { withCleanup, withSyncCleanup } from "../ts-lib/outcome.ts";
import {
  type LedgerRunRecord,
  type RunManifest,
  safeJobToken,
} from "./common.ts";
import {
  areAllChecksGreen,
  collectRetainedRootPaths,
  isPublishAllowed,
  parseLedger,
  retainLedgerRuns,
  runPublish,
} from "./publish.ts";

const SHA = (ch: string): string => ch.repeat(40);

const storePath = (ch: string, label: string): string =>
  `/nix/store/${ch.repeat(32)}-${label}`;

const makeRun = (
  branch: string,
  runId: string,
  finishedAt: string,
  isAllChecksGreen: boolean,
  ch: string,
): LedgerRunRecord => ({
  allChecksGreen: isAllChecksGreen,
  branch,
  finishedAt,
  jobs: {
    contracts: {
      drvPath: storePath(ch, "contracts.drv"),
      outputs: { out: storePath(ch, "contracts") },
      status: isAllChecksGreen ? "ok" : "failed",
    },
    "nixos-yifuwuqi": {
      drvPath: storePath(ch, "nixos-yifuwuqi.drv"),
      outputs: { out: storePath(ch, "nixos-yifuwuqi") },
      status: "ok",
    },
  },
  repository: "yi/nixos",
  revision: SHA(ch),
  runId,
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

const parseFixture = (value: unknown) =>
  parseLedger(JSON.stringify(value), "fixture");

test("ledger decoding rejects invalid versions, statuses and output paths", () => {
  const run = makeRun("develop", "42", "2026-01-01T00:00:00Z", true, "a");
  const ledger = { runs: [run], version: 1 };

  assert.deepEqual(parseFixture(ledger), ledger);
  assert.throws(
    () => parseFixture({ ...ledger, version: 2 }),
    /invalid cache ledger schema/,
  );

  for (const patch of [{ status: "pending" }, { outputs: { out: 1 } }]) {
    const jobs = { contracts: { ...run.jobs["contracts"], ...patch } };
    assert.throws(
      () => parseFixture({ ...ledger, runs: [{ ...run, jobs }] }),
      /invalid cache ledger schema/,
    );
  }
});

test("isPublishAllowed enforces I1: push/workflow_dispatch on allowed branches only", () => {
  assert.equal(isPublishAllowed("push", "develop", ["main", "develop"]), true);
  assert.equal(
    isPublishAllowed("workflow_dispatch", "main", ["main", "develop"]),
    true,
  );
  assert.equal(
    isPublishAllowed("pull_request", "develop", ["main", "develop"]),
    false,
  );
  assert.equal(
    isPublishAllowed("push", "bot/auto-maintenance", ["main", "develop"]),
    false,
  );
  assert.equal(
    isPublishAllowed("schedule", "develop", ["main", "develop"]),
    false,
  );
});

test("areAllChecksGreen ignores host jobs and rejects vacuous zero-check runs", () => {
  assert.equal(
    areAllChecksGreen({
      "deploy-yifuwuqi": {
        drvPath: storePath("a", "d.drv"),
        outputs: { out: storePath("a", "d") },
        status: "ok",
      },
      "nixos-yifuwuqi": {
        drvPath: storePath("a", "n.drv"),
        outputs: { out: storePath("a", "n") },
        status: "ok",
      },
    }),
    false,
  );
  assert.equal(
    areAllChecksGreen({
      contracts: {
        drvPath: storePath("b", "c.drv"),
        outputs: { out: storePath("b", "c") },
        status: "ok",
      },
      "nixos-yixiaoqing": {
        drvPath: storePath("c", "x.drv"),
        outputs: { out: storePath("c", "x") },
        status: "failed",
      },
    }),
    true,
  );
});

test("retainLedgerRuns retains newest 3 per branch plus latest all-green rollback baseline", () => {
  const green1 = makeRun(
    "develop",
    "run-1",
    "2026-12-26T01:00:00.000Z",
    true,
    "1",
  );

  const bad2 = makeRun(
    "develop",
    "run-2",
    "2026-12-26T02:00:00.000Z",
    false,
    "2",
  );

  const bad3 = makeRun(
    "develop",
    "run-3",
    "2026-12-26T03:00:00.000Z",
    false,
    "3",
  );

  const bad4 = makeRun(
    "develop",
    "run-4",
    "2026-12-26T04:00:00.000Z",
    false,
    "4",
  );

  const main1 = makeRun(
    "main",
    "main-1",
    "2026-12-26T01:30:00.000Z",
    true,
    "a",
  );

  const afterFour = retainLedgerRuns([green1, bad2, bad3, main1], bad4, 3);
  assert.deepEqual(
    afterFour.map((run) => `${run.branch}:${run.runId}`),
    [
      "develop:run-4",
      "develop:run-3",
      "develop:run-2",
      "develop:run-1",
      "main:main-1",
    ],
  );

  // Once a newer all-green run lands, the old green1 expires outside the window.
  const green5 = makeRun(
    "develop",
    "run-5",
    "2026-12-26T05:00:00.000Z",
    true,
    "5",
  );

  const afterFive = retainLedgerRuns(afterFour, green5, 3);
  assert.deepEqual(
    afterFive.map((run) => `${run.branch}:${run.runId}`),
    ["develop:run-5", "develop:run-4", "develop:run-3", "main:main-1"],
  );

  // Failed jobs never enter retained GC roots.
  const roots = collectRetainedRootPaths(afterFive);
  assert.ok(roots.has(storePath("5", "contracts")));
  assert.ok(!roots.has(storePath("4", "contracts")));
  assert.ok(roots.has(storePath("4", "nixos-yifuwuqi")));
});

test("property: retainLedgerRuns is idempotent, order-invariant, and bounded per branch", () => {
  const random = mulberry32(0x20_26_12_27);

  const runs: LedgerRunRecord[] = [
    makeRun("develop", "r1", "2026-12-26T01:00:00.000Z", true, "1"),
    makeRun("develop", "r2", "2026-12-26T02:00:00.000Z", false, "2"),
    makeRun("develop", "r3", "2026-12-26T03:00:00.000Z", false, "3"),
    makeRun("develop", "r4", "2026-12-26T04:00:00.000Z", false, "4"),
    makeRun("develop", "r5", "2026-12-26T05:00:00.000Z", false, "5"),
    makeRun("main", "m1", "2026-12-26T01:00:00.000Z", true, "a"),
    makeRun("main", "m2", "2026-12-26T02:00:00.000Z", true, "b"),
    makeRun("main", "m3", "2026-12-26T03:00:00.000Z", true, "c"),
    makeRun("main", "m4", "2026-12-26T04:00:00.000Z", true, "d"),
  ];

  const incoming = makeRun(
    "develop",
    "r6",
    "2026-12-26T06:00:00.000Z",
    false,
    "6",
  );

  const baseline = retainLedgerRuns(runs, incoming, 3);

  // Idempotent on re-publish of the same incoming run.
  assert.deepEqual(retainLedgerRuns(baseline, incoming, 3), baseline);

  // Per-branch cap <= keepPerBranch + 1 and preserves latest green.
  const developmentRuns = baseline.filter((run) => run.branch === "develop");
  const mainRuns = baseline.filter((run) => run.branch === "main");
  assert.ok(developmentRuns.length <= 4);
  assert.ok(
    developmentRuns.some((run) => run.runId === "r1" && run.allChecksGreen),
  );
  assert.equal(mainRuns.length, 3);

  for (let trial = 0; trial < 100; trial += 1) {
    assert.deepEqual(
      retainLedgerRuns(shuffle(runs, random), incoming, 3),
      baseline,
    );
  }
});

test("runPublish rejects PR events, publishes valid closures atomically, and cleans per-run gcroots", async () => {
  const root = mkdtempSync(path.join(tmpdir(), "ci-bridge-publish-"));

  await withCleanup(
    async () => {
      const store = path.join(root, "store");
      const runsDirectory = path.join(root, "runs");
      const gcRootsBase = path.join(root, "ci-runs-gcroots");
      const gcRootsCache = path.join(root, "cache-gcroots");
      const hostDatabase = path.join(root, "host.sqlite");
      const cacheDatabase = path.join(root, "cache", "db.sqlite");
      const ledgerPath = path.join(root, "cache", "ledger.json");
      const lockPath = path.join(root, "cache", ".publish.lock");

      mkdirSync(store, { recursive: true });
      // Note: collectRetainedRootPaths requires /nix/store/ prefix; use fake /nix/store paths
      // for pure tests above, and here verify end-to-end rejection + publish wiring.
      const drvOk = path.join(store, "aaaa-ok.drv");
      const outOk = path.join(store, "aaaa-ok");
      writeFileSync(drvOk, "drv");
      writeFileSync(outOk, "out");

      const database = new DatabaseSync(hostDatabase);

      withSyncCleanup(
        () => {
          database.exec(`
            CREATE TABLE ValidPaths (
              id integer primary key autoincrement not null,
              path text unique not null, hash text not null,
              registrationTime integer not null, deriver text,
              narSize integer, ultimate integer, sigs text, ca text
            );
            CREATE TABLE Refs (
              referrer integer not null, reference integer not null,
              primary key (referrer, reference)
            );
            CREATE TABLE DerivationOutputs (
              drv integer not null, id text not null, path text not null,
              primary key (drv, id)
            );
          `);

          const ins = database.prepare(
            "INSERT INTO ValidPaths (id, path, hash, registrationTime, narSize) VALUES (?, ?, ?, ?, ?)",
          );

          ins.run(1, drvOk, "sha256:00", 1, 3);
          ins.run(2, outOk, "sha256:11", 1, 3);
        },
        () => {
          database.close();
        },
      );

      // 1. PR event refused without creating ledger or cache DB.
      const prRunDirectory = path.join(runsDirectory, "pr-1");
      mkdirSync(prRunDirectory, { recursive: true });

      const prManifest: RunManifest = {
        branch: "develop",
        evaluatedAt: "2026-12-26T00:00:00.000Z",
        event: "pull_request",
        jobs: {
          contracts: { cached: true, drvPath: drvOk, outputs: { out: outOk } },
        },
        repository: "yi/nixos",
        revision: SHA("a"),
        runKey: "pr-1",
        version: 1,
      };

      writeFileSync(
        path.join(prRunDirectory, "manifest.json"),
        JSON.stringify(prManifest),
      );

      await assert.rejects(
        runPublish({
          allowedBranches: ["main", "develop"],
          cacheDatabasePath: cacheDatabase,
          gcRootsBaseDirectory: gcRootsBase,
          gcRootsDirectory: gcRootsCache,
          hostDatabasePath: hostDatabase,
          keepPerBranch: 3,
          ledgerPath,
          lockPath,
          runKey: "pr-1",
          runsDirectory,
        }),
        /publish refused for event 'pull_request'/,
      );
      assert.equal(existsSync(ledgerPath), false);
      assert.equal(existsSync(cacheDatabase), false);

      // 2. Push event on develop publishes ledger and removes per-run gcroots.
      const pushRunDirectory = path.join(runsDirectory, "push-1");
      mkdirSync(path.join(pushRunDirectory, "results"), { recursive: true });
      mkdirSync(path.join(gcRootsBase, "push-1"), { recursive: true });
      writeFileSync(path.join(gcRootsBase, "push-1", "sentinel"), "x");

      const pushManifest: RunManifest = {
        branch: "develop",
        evaluatedAt: "2026-12-26T00:00:00.000Z",
        event: "push",
        jobs: {
          contracts: { cached: false, drvPath: drvOk, outputs: { out: outOk } },
        },
        repository: "yi/nixos",
        revision: SHA("b"),
        runKey: "push-1",
        version: 1,
      };

      writeFileSync(
        path.join(pushRunDirectory, "manifest.json"),
        JSON.stringify(pushManifest),
      );
      writeFileSync(
        path.join(
          pushRunDirectory,
          "results",
          `${safeJobToken("contracts")}.json`,
        ),
        JSON.stringify({
          drvPath: drvOk,
          durationMs: 10,
          exitCode: 0,
          finishedAt: "2026-12-26T00:01:00.000Z",
          job: "contracts",
          mode: "local",
          outputs: { out: outOk },
          status: "ok",
        }),
      );

      const summary = await runPublish({
        allowedBranches: ["main", "develop"],
        cacheDatabasePath: cacheDatabase,
        gcRootsBaseDirectory: gcRootsBase,
        gcRootsDirectory: gcRootsCache,
        hostDatabasePath: hostDatabase,
        keepPerBranch: 3,
        ledgerPath,
        lockPath,
        runKey: "push-1",
        runsDirectory,
      });

      assert.equal(summary.allChecksGreen, true);
      assert.equal(summary.okJobs, 1);
      assert.equal(existsSync(path.join(gcRootsBase, "push-1")), false);
      assert.ok(lstatSync(ledgerPath).isFile());
      const ledger = parseLedger(readFileSync(ledgerPath, "utf8"), ledgerPath);
      assert.equal(ledger.runs.length, 1);
      assert.equal(ledger.runs[0]?.revision, SHA("b"));
    },
    () => {
      rmSync(root, { force: true, recursive: true });
    },
  );
});
