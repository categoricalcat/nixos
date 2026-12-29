// Flake evaluation, best-effort upstream pre-substitution, local DB filtering,
// GC root pinning, and compact matrix generation for Forgejo Actions CI.

import { spawn } from "node:child_process";
import { mkdirSync } from "node:fs";
import path from "node:path";

import { writeFileAtomic } from "../ts-lib/fs.ts";
import { isRecord } from "../ts-lib/guards.ts";
import { stringifyJson } from "../ts-lib/json.ts";
import { compareCodeUnit } from "../ts-lib/strings.ts";
import { ensureGcRoots, queryValidStorePaths } from "./cache.ts";
import {
  assertRunKey,
  commandExitCode,
  DEPLOY_JOB_PREFIX,
  type ManifestJob,
  NIXOS_JOB_PREFIX,
  normalizeRepository,
  REVISION_RE,
  type RunManifest,
  STORE_PREFIX,
  withFileLock,
} from "./common.ts";

export interface EvalJobEntry {
  attr: string;
  cacheStatus: "cached" | "local" | "notBuilt" | undefined;
  drvPath: string;
  outputs: Record<string, string>;
}

export interface EvalJobError {
  attr: string;
  error: string;
}

export interface EvalOptions {
  branch: string;
  evalLockPath: string;
  event: string;
  flakeRef: string;
  gcRootsBaseDirectory: string;
  hostDatabasePath: string;
  maxMemoryMiB: number;
  repository: string;
  revision: string;
  runKey: string;
  runsDirectory: string;
  workers: number;
}

export interface EvalSummary {
  cachedCount: number;
  manifest: RunManifest;
  manifestPath: string;
  matrix: MatrixItem[];
  runKey: string;
  totalJobs: number;
  uncachedCount: number;
}

export interface MatrixItem {
  after?: MatrixJobReference;
  drvPath: string;
  job: string;
}

export interface MatrixJobReference {
  drvPath: string;
  job: string;
}

export interface ParsedEvalJobs {
  errors: EvalJobError[];
  jobs: EvalJobEntry[];
}

const parseOutputs = (raw: unknown): Record<string, string> => {
  if (!isRecord(raw)) return {};

  const entries: [string, string][] = [];

  for (const key of Object.keys(raw).toSorted(compareCodeUnit)) {
    const value = raw[key];

    if (typeof value === "string" && value.startsWith(STORE_PREFIX)) {
      entries.push([key, value]);
    }
  }

  return Object.fromEntries(entries);
};

const VALID_CACHE_STATUSES = new Set(["cached", "local", "notBuilt"]);

const parseCacheStatus = (
  raw: unknown,
): "cached" | "local" | "notBuilt" | undefined =>
  typeof raw === "string" && VALID_CACHE_STATUSES.has(raw)
    ? (raw as "cached" | "local" | "notBuilt")
    : undefined;

export const parseEvalJobsOutput = (ndjson: string): ParsedEvalJobs => {
  const errors: EvalJobError[] = [];
  const jobs: EvalJobEntry[] = [];
  const seen = new Set<string>();

  for (const rawLine of ndjson.split("\n")) {
    const line = rawLine.trim();
    if (line === "") continue;

    const parsed: unknown = JSON.parse(line);

    if (!isRecord(parsed)) {
      throw new Error(`unexpected non-object nix-eval-jobs line: ${line}`);
    }

    const attribute = typeof parsed["attr"] === "string" ? parsed["attr"] : "";

    if (typeof parsed["error"] === "string") {
      errors.push({ attr: attribute || "<unknown>", error: parsed["error"] });
      continue;
    }

    const drvPath = parsed["drvPath"];
    const outputs = parseOutputs(parsed["outputs"]);

    if (
      attribute === "" ||
      typeof drvPath !== "string" ||
      !drvPath.startsWith(STORE_PREFIX) ||
      Object.keys(outputs).length === 0
    ) {
      throw new Error(`malformed nix-eval-jobs entry for '${attribute}'`);
    }

    if (seen.has(attribute)) {
      throw new Error(`duplicate nix-eval-jobs attribute '${attribute}'`);
    }

    seen.add(attribute);
    jobs.push({
      attr: attribute,
      cacheStatus: parseCacheStatus(parsed["cacheStatus"]),
      drvPath,
      outputs,
    });
  }

  return { errors, jobs };
};

const prefixedHost = (job: string, prefix: string): string | undefined =>
  job.startsWith(prefix) && job.length > prefix.length
    ? job.slice(prefix.length)
    : undefined;

const deployCompanionFor = (
  jobAttribute: string,
  uncached: ReadonlyMap<string, EvalJobEntry>,
): EvalJobEntry | undefined => {
  const host = prefixedHost(jobAttribute, NIXOS_JOB_PREFIX);
  return host === undefined
    ? undefined
    : uncached.get(`${DEPLOY_JOB_PREFIX}${host}`);
};

const isPairedDeployJob = (
  jobAttribute: string,
  uncached: ReadonlyMap<string, EvalJobEntry>,
): boolean => {
  const host = prefixedHost(jobAttribute, DEPLOY_JOB_PREFIX);
  return host !== undefined && uncached.has(`${NIXOS_JOB_PREFIX}${host}`);
};

const isJobLocallyCached = (
  job: EvalJobEntry,
  validPaths: ReadonlySet<string>,
): boolean => {
  const outputValues = Object.values(job.outputs);
  return (
    validPaths.has(job.drvPath) &&
    outputValues.length > 0 &&
    outputValues.every((outputPath) => validPaths.has(outputPath))
  );
};

// Pairs uncached `deploy-<host>` wrappers onto their uncached `nixos-<host>`
// matrix entry (`after`) so the host closure builds first, owns the build log,
// and never competes for a second runner or local flock slot. When `nixos-<host>`
// is already cached, an uncached `deploy-<host>` still enters the matrix alone.
export const selectUncachedMatrix = (
  jobs: readonly EvalJobEntry[],
  validPaths: ReadonlySet<string>,
): {
  manifestJobs: Record<string, ManifestJob>;
  matrix: MatrixItem[];
  uncachedCount: number;
} => {
  const ordered = jobs.toSorted((left, right) =>
    compareCodeUnit(left.attr, right.attr),
  );

  const uncached = new Map<string, EvalJobEntry>();

  for (const job of ordered) {
    if (!isJobLocallyCached(job, validPaths)) {
      uncached.set(job.attr, job);
    }
  }

  const manifestJobs: Record<string, ManifestJob> = {};
  const matrix: MatrixItem[] = [];

  for (const job of ordered) {
    if (!uncached.has(job.attr)) {
      manifestJobs[job.attr] = {
        cached: true,
        drvPath: job.drvPath,
        outputs: job.outputs,
      };
      continue;
    }

    const companion = deployCompanionFor(job.attr, uncached);
    manifestJobs[job.attr] = {
      ...(companion !== undefined && { after: companion.attr }),
      cached: false,
      drvPath: job.drvPath,
      outputs: job.outputs,
    };

    if (isPairedDeployJob(job.attr, uncached)) continue;

    matrix.push({
      ...(companion !== undefined && {
        after: { drvPath: companion.drvPath, job: companion.attr },
      }),
      drvPath: job.drvPath,
      job: job.attr,
    });
  }

  return { manifestJobs, matrix, uncachedCount: uncached.size };
};

const runCommandCaptureStdout = (
  command: string,
  arguments_: readonly string[],
): Promise<{ exitCode: number; stdout: string }> =>
  new Promise((resolve, reject) => {
    const child = spawn(command, arguments_, {
      stdio: ["ignore", "pipe", "inherit"],
    });

    const chunks: Buffer[] = [];

    child.stdout.on("data", (chunk: Buffer) => {
      chunks.push(chunk);
    });
    child.once("error", reject);
    child.once("close", (code, signal) => {
      resolve({
        exitCode: commandExitCode(code, signal),
        stdout: Buffer.concat(chunks).toString("utf8"),
      });
    });
  });

const runCommandInherit = (
  command: string,
  arguments_: readonly string[],
): Promise<number> =>
  new Promise((resolve, reject) => {
    const child = spawn(command, arguments_, {
      stdio: ["ignore", "inherit", "inherit"],
    });

    child.once("error", reject);
    child.once("close", (code, signal) => {
      resolve(commandExitCode(code, signal));
    });
  });

const collectCandidateStorePaths = (
  jobs: readonly EvalJobEntry[],
): string[] => {
  const candidates: string[] = [];

  for (const job of jobs) {
    candidates.push(job.drvPath, ...Object.values(job.outputs));
  }

  return candidates;
};

const bestEffortPresubstitute = async (
  jobs: readonly EvalJobEntry[],
): Promise<void> => {
  const installables = jobs
    .filter((job) => job.cacheStatus === "cached")
    .map((job) => `${job.drvPath}^*`);

  if (installables.length === 0) return;

  console.error(
    `ci-bridge eval: pre-substituting ${installables.length} upstream-cached derivation(s)`,
  );

  const exitCode = await runCommandInherit("nix", [
    "--extra-experimental-features",
    "nix-command flakes",
    "build",
    "--no-link",
    "--keep-going",
    "--option",
    "max-jobs",
    "0",
    "--option",
    "builders",
    "",
    "--",
    ...installables,
  ]);

  if (exitCode !== 0) {
    console.error(
      `ci-bridge eval: pre-substitution exited ${exitCode}; uncached jobs will enter the build matrix`,
    );
  }
};

export const runEval = async (options: EvalOptions): Promise<EvalSummary> => {
  const runKey = assertRunKey(options.runKey);
  const repository = normalizeRepository(options.repository);
  const revision = options.revision.toLowerCase();

  if (repository === "") {
    throw new Error(`invalid repository: ${options.repository}`);
  }

  if (!REVISION_RE.test(revision)) {
    throw new Error(`invalid 40-hex revision: ${options.revision}`);
  }

  return withFileLock(options.evalLockPath, async () => {
    const runDirectory = path.join(options.runsDirectory, runKey);
    const runGcRootsDirectory = path.join(options.gcRootsBaseDirectory, runKey);
    mkdirSync(runDirectory, { recursive: true });
    mkdirSync(runGcRootsDirectory, { recursive: true });

    const evalResult = await runCommandCaptureStdout("nix-eval-jobs", [
      "--flake",
      options.flakeRef,
      "--workers",
      String(options.workers),
      "--max-memory-size",
      String(options.maxMemoryMiB),
      "--check-cache-status",
      "--shallow-cache-status",
      "--gc-roots-dir",
      runGcRootsDirectory,
    ]);

    const { errors, jobs } = parseEvalJobsOutput(evalResult.stdout);

    for (const entry of errors) {
      console.error(
        `ci-bridge eval: error evaluating ${entry.attr}:\n${entry.error}`,
      );
    }

    if (evalResult.exitCode !== 0 || errors.length > 0) {
      throw new Error(
        `nix-eval-jobs failed (exit ${evalResult.exitCode}, ${errors.length} job error(s))`,
      );
    }

    if (jobs.length === 0) {
      throw new Error(
        `nix-eval-jobs returned zero jobs for ${options.flakeRef}`,
      );
    }

    await bestEffortPresubstitute(jobs);

    // Pin currently valid .drvs and reused outputs into runGcRootsDirectory
    // BEFORE confirming validity so concurrent GC cannot evict inputs mid-run.
    const candidatePaths = collectCandidateStorePaths(jobs);

    const initialValid = queryValidStorePaths(
      options.hostDatabasePath,
      candidatePaths,
    );

    ensureGcRoots(runGcRootsDirectory, initialValid);

    const confirmedValid = queryValidStorePaths(
      options.hostDatabasePath,
      candidatePaths,
    );

    const { manifestJobs, matrix, uncachedCount } = selectUncachedMatrix(
      jobs,
      confirmedValid,
    );

    const manifest: RunManifest = {
      branch: options.branch,
      evaluatedAt: new Date().toISOString(),
      event: options.event,
      jobs: manifestJobs,
      repository,
      revision,
      runKey,
      version: 1,
    };

    const manifestPath = path.join(runDirectory, "manifest.json");
    writeFileAtomic(manifestPath, stringifyJson(manifest));

    return {
      cachedCount: jobs.length - uncachedCount,
      manifest,
      manifestPath,
      matrix,
      runKey,
      totalJobs: jobs.length,
      uncachedCount,
    };
  });
};
