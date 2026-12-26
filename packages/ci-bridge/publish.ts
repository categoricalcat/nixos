// Crash-safe Harmonia binary cache publisher and ledger retention engine.
//
// Invariants enforced:
// - I1 (Cache isolation): refuses any event outside push/workflow_dispatch or
//   any branch outside allowedBranches before touching cache state.
// - I2 (Crash-safe publish): exclusive flock(.publish.lock) + strict order:
//   1. ensureGcRoots (additive)
//   2. syncIsolatedCacheDatabase (atomic single-tx SQLite, journal_mode=DELETE)
//   3. atomic temp+fsync+rename of ledger.json
//   4. pruneGcRoots + remove per-run gcroots directory

import { existsSync, readFileSync, rmSync } from "node:fs";
import path from "node:path";

import {
  type CacheSyncStats,
  ensureGcRoots,
  pruneGcRoots,
  queryValidStorePaths,
  syncIsolatedCacheDatabase,
} from "./cache.ts";
import {
  assertRunKey,
  type BuildResultRecord,
  type CacheLedger,
  compareCodeUnit,
  isHostJob,
  isRecord,
  type LedgerJobRecord,
  type LedgerJobStatus,
  type LedgerRunRecord,
  normalizeRepository,
  REVISION_RE,
  type RunManifest,
  safeJobToken,
  STORE_PREFIX,
  withFileLock,
  writeFileAtomic,
} from "./common.ts";

export interface PublishOptions {
  allowedBranches: readonly string[];
  cacheDatabasePath: string;
  gcRootsBaseDirectory: string;
  gcRootsDirectory: string;
  hostDatabasePath: string;
  keepPerBranch: number;
  ledgerPath: string;
  lockPath: string;
  runKey: string;
  runsDirectory: string;
}

export interface PublishSummary {
  allChecksGreen: boolean;
  branch: string;
  failedJobs: number;
  missingJobs: number;
  okJobs: number;
  prunedRoots: number;
  retainedRuns: number;
  revision: string;
  runId: string;
  syncStats: CacheSyncStats;
}

const ALLOWED_EVENTS = new Set(["push", "workflow_dispatch"]);

export const isPublishAllowed = (
  event: string,
  branch: string,
  allowedBranches: readonly string[],
): boolean => ALLOWED_EVENTS.has(event) && allowedBranches.includes(branch);

export const areAllChecksGreen = (
  jobs: Readonly<Record<string, LedgerJobRecord>>,
): boolean => {
  const nonHost = Object.entries(jobs).filter(([name]) => !isHostJob(name));
  return nonHost.length > 0 && nonHost.every(([, job]) => job.status === "ok");
};

const compareRunsNewestFirst = (
  left: LedgerRunRecord,
  right: LedgerRunRecord,
): number => {
  const timeOrder = compareCodeUnit(right.finishedAt, left.finishedAt);
  return timeOrder === 0 ? compareCodeUnit(right.runId, left.runId) : timeOrder;
};

// Pure retention policy:
// - Upsert incoming run by (branch, runId) for idempotence.
// - Per branch, retain newest `keepPerBranch` runs PLUS the newest
//   `allChecksGreen` run if it fell outside that window (rollback baseline).
export const retainLedgerRuns = (
  existingRuns: readonly LedgerRunRecord[],
  incomingRun: LedgerRunRecord,
  keepPerBranch = 3,
): LedgerRunRecord[] => {
  const byKey: Record<string, LedgerRunRecord> = {};

  for (const run of existingRuns) {
    byKey[`${run.branch}\0${run.runId}`] = run;
  }

  byKey[`${incomingRun.branch}\0${incomingRun.runId}`] = incomingRun;

  const allRuns = Object.values(byKey);
  const branches = [...new Set(allRuns.map((run) => run.branch))].toSorted(
    compareCodeUnit,
  );
  const retained: LedgerRunRecord[] = [];
  const cap = Math.max(0, keepPerBranch);

  for (const branch of branches) {
    const ordered = allRuns
      .filter((run) => run.branch === branch)
      .toSorted(compareRunsNewestFirst);
    const kept = ordered.slice(0, cap);
    const keptIds = new Set(kept.map((run) => run.runId));
    const latestGreen = ordered.find((run) => run.allChecksGreen);

    if (latestGreen !== undefined && !keptIds.has(latestGreen.runId)) {
      kept.push(latestGreen);
    }

    retained.push(...kept);
  }

  return retained;
};

const addJobRoots = (job: LedgerJobRecord, roots: Set<string>): void => {
  if (job.status !== "ok") return;
  if (job.drvPath.startsWith(STORE_PREFIX)) roots.add(job.drvPath);

  for (const outputPath of Object.values(job.outputs)) {
    if (outputPath.startsWith(STORE_PREFIX)) roots.add(outputPath);
  }
};

export const collectRetainedRootPaths = (
  runs: readonly LedgerRunRecord[],
): Set<string> => {
  const roots = new Set<string>();

  for (const run of runs) {
    for (const job of Object.values(run.jobs)) {
      addJobRoots(job, roots);
    }
  }

  return roots;
};

const VALID_JOB_STATUSES = new Set(["failed", "missing", "ok"]);

const isLedgerJobRecord = (value: unknown): value is LedgerJobRecord => {
  if (!isRecord(value)) return false;

  const status = value["status"];
  const drvPath = value["drvPath"];
  const outputs = value["outputs"];

  return (
    typeof status === "string" &&
    VALID_JOB_STATUSES.has(status) &&
    typeof drvPath === "string" &&
    isRecord(outputs) &&
    Object.values(outputs).every((entry) => typeof entry === "string")
  );
};

const isLedgerRunRecord = (value: unknown): value is LedgerRunRecord => {
  if (!isRecord(value)) return false;

  const jobs = value["jobs"];

  return (
    typeof value["allChecksGreen"] === "boolean" &&
    typeof value["branch"] === "string" &&
    typeof value["finishedAt"] === "string" &&
    typeof value["repository"] === "string" &&
    typeof value["revision"] === "string" &&
    typeof value["runId"] === "string" &&
    isRecord(jobs) &&
    Object.values(jobs).every((entry) => isLedgerJobRecord(entry))
  );
};

export const parseLedger = (
  rawText: string,
  sourceLabel: string,
): CacheLedger => {
  const parsed: unknown = JSON.parse(rawText);

  if (
    !isRecord(parsed) ||
    parsed["version"] !== 1 ||
    !Array.isArray(parsed["runs"]) ||
    parsed["runs"].some((entry) => !isLedgerRunRecord(entry))
  ) {
    throw new Error(`invalid cache ledger schema: ${sourceLabel}`);
  }

  return { runs: parsed["runs"], version: 1 };
};

const loadManifest = (manifestPath: string): RunManifest => {
  const parsed: unknown = JSON.parse(readFileSync(manifestPath, "utf8"));

  if (
    !isRecord(parsed) ||
    parsed["version"] !== 1 ||
    typeof parsed["branch"] !== "string" ||
    typeof parsed["event"] !== "string" ||
    typeof parsed["repository"] !== "string" ||
    typeof parsed["revision"] !== "string" ||
    typeof parsed["runKey"] !== "string" ||
    !isRecord(parsed["jobs"])
  ) {
    throw new Error(`invalid run manifest: ${manifestPath}`);
  }

  return parsed as unknown as RunManifest;
};

const loadBuildResult = (resultPath: string): BuildResultRecord | null => {
  if (!existsSync(resultPath)) return null;

  const parsed: unknown = JSON.parse(readFileSync(resultPath, "utf8"));

  return !isRecord(parsed) ||
    typeof parsed["drvPath"] !== "string" ||
    typeof parsed["job"] !== "string" ||
    (parsed["status"] !== "ok" && parsed["status"] !== "failed")
    ? null
    : (parsed as unknown as BuildResultRecord);
};

const collectCandidateJobs = (
  manifest: RunManifest,
  runDirectory: string,
): {
  candidateOkJobs: Set<string>;
  candidateStorePaths: string[];
  rawStatus: Map<string, LedgerJobStatus>;
} => {
  const candidateOkJobs = new Set<string>();
  const rawStatus = new Map<string, LedgerJobStatus>();
  const candidateStorePaths: string[] = [];

  for (const jobName of Object.keys(manifest.jobs).toSorted(compareCodeUnit)) {
    const spec = manifest.jobs[jobName];
    if (spec === undefined) continue;

    if (spec.cached) {
      candidateOkJobs.add(jobName);
      candidateStorePaths.push(spec.drvPath, ...Object.values(spec.outputs));
      continue;
    }

    const resultPath = path.join(
      runDirectory,
      "results",
      `${safeJobToken(jobName)}.json`,
    );
    const result = loadBuildResult(resultPath);

    if (result === null) {
      rawStatus.set(jobName, "missing");
    } else if (result.status === "ok" && result.drvPath === spec.drvPath) {
      candidateOkJobs.add(jobName);
      candidateStorePaths.push(spec.drvPath, ...Object.values(spec.outputs));
    } else {
      rawStatus.set(jobName, "failed");
    }
  }

  return { candidateOkJobs, candidateStorePaths, rawStatus };
};

const resolveJobStatus = (
  jobName: string,
  drvPath: string,
  outputs: Record<string, string>,
  candidateOkJobs: ReadonlySet<string>,
  rawStatus: ReadonlyMap<string, LedgerJobStatus>,
  validPaths: ReadonlySet<string>,
): LedgerJobStatus => {
  if (!candidateOkJobs.has(jobName)) {
    return rawStatus.get(jobName) ?? "missing";
  }

  const outputPaths = Object.values(outputs);
  const isValid =
    validPaths.has(drvPath) &&
    outputPaths.length > 0 &&
    outputPaths.every((outputPath) => validPaths.has(outputPath));
  return isValid ? "ok" : "missing";
};

const classifyRunJobs = (
  manifest: RunManifest,
  runDirectory: string,
  hostDatabasePath: string,
): {
  failedJobs: number;
  jobs: Record<string, LedgerJobRecord>;
  missingJobs: number;
  okJobs: number;
} => {
  const { candidateOkJobs, candidateStorePaths, rawStatus } =
    collectCandidateJobs(manifest, runDirectory);
  const validPaths = queryValidStorePaths(
    hostDatabasePath,
    candidateStorePaths,
  );
  const jobs: Record<string, LedgerJobRecord> = {};
  let okJobs = 0;
  let failedJobs = 0;
  let missingJobs = 0;

  for (const jobName of Object.keys(manifest.jobs).toSorted(compareCodeUnit)) {
    const spec = manifest.jobs[jobName];
    if (spec === undefined) continue;

    const status = resolveJobStatus(
      jobName,
      spec.drvPath,
      spec.outputs,
      candidateOkJobs,
      rawStatus,
      validPaths,
    );
    jobs[jobName] = { drvPath: spec.drvPath, outputs: spec.outputs, status };

    if (status === "ok") okJobs += 1;
    else if (status === "failed") failedJobs += 1;
    else missingJobs += 1;
  }

  return { failedJobs, jobs, missingJobs, okJobs };
};

export const runPublish = async (
  options: PublishOptions,
): Promise<PublishSummary> => {
  const runKey = assertRunKey(options.runKey);
  const runDirectory = path.join(options.runsDirectory, runKey);
  const manifest = loadManifest(path.join(runDirectory, "manifest.json"));
  const repository = normalizeRepository(manifest.repository);
  const revision = manifest.revision.toLowerCase();

  if (
    !isPublishAllowed(manifest.event, manifest.branch, options.allowedBranches)
  ) {
    throw new Error(
      `publish refused for event '${manifest.event}' on branch '${manifest.branch}' (allowed branches: ${options.allowedBranches.join(", ")})`,
    );
  }

  if (repository === "" || !REVISION_RE.test(revision)) {
    throw new Error(
      `publish refused for malformed repository/revision: ${manifest.repository}@${manifest.revision}`,
    );
  }

  return withFileLock(options.lockPath, () => {
    const { failedJobs, jobs, missingJobs, okJobs } = classifyRunJobs(
      manifest,
      runDirectory,
      options.hostDatabasePath,
    );
    const isAllChecksGreen = areAllChecksGreen(jobs);
    const incomingRun: LedgerRunRecord = {
      allChecksGreen: isAllChecksGreen,
      branch: manifest.branch,
      finishedAt: new Date().toISOString(),
      jobs,
      repository,
      revision,
      runId: runKey,
    };

    const existingLedger: CacheLedger = existsSync(options.ledgerPath)
      ? parseLedger(
          readFileSync(options.ledgerPath, "utf8"),
          options.ledgerPath,
        )
      : { runs: [], version: 1 };
    const retainedRuns = retainLedgerRuns(
      existingLedger.runs,
      incomingRun,
      options.keepPerBranch,
    );
    const rootPaths = collectRetainedRootPaths(retainedRuns);

    // Crash-safe order (I2):
    // 1. Add new GC roots first.
    ensureGcRoots(options.gcRootsDirectory, rootPaths);

    // 2. Atomically sync isolated Harmonia SQLite DB.
    const syncStats = syncIsolatedCacheDatabase(
      options.hostDatabasePath,
      options.cacheDatabasePath,
      rootPaths,
    );

    // 3. Atomically replace ledger.json.
    const nextLedger: CacheLedger = { runs: retainedRuns, version: 1 };
    writeFileAtomic(
      options.ledgerPath,
      `${JSON.stringify(nextLedger, null, 2)}\n`,
      0o644,
    );

    // 4. Prune expired GC roots and per-run GC roots last.
    const prunedRoots = pruneGcRoots(options.gcRootsDirectory, rootPaths);
    const runGcRootsDirectory = path.join(options.gcRootsBaseDirectory, runKey);
    rmSync(runGcRootsDirectory, { force: true, recursive: true });

    return {
      allChecksGreen: isAllChecksGreen,
      branch: manifest.branch,
      failedJobs,
      missingJobs,
      okJobs,
      prunedRoots,
      retainedRuns: retainedRuns.length,
      revision,
      runId: runKey,
      syncStats,
    };
  });
};
