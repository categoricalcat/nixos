// Hydra evaluation and build watch decisions.

import { readFileSync } from "node:fs";
import { setTimeout as delay } from "node:timers/promises";

import {
  areRecordsEqual,
  compareCodeUnit,
  type ExpectedJobSpec,
  fetchBuild,
  fetchBuildLog,
  fetchEvaluationBuilds,
  fetchFailedSteps,
  fetchJobsetEvaluations,
  fetchRunningSteps,
  httpJson,
  type HydraBuild,
  type HydraEvaluation,
  type HydraFailedStep,
  type HydraRunningStep,
  indexBuilds,
  isRecord,
  isTransientFetchError,
  type NormalizedBuild,
  parseFlakeRevision,
  trimTrailingSlash,
} from "./hydra.ts";
import { type LiveLogSession, openLiveLog } from "./live-log.ts";

export type ExpectedJobs = readonly string[] | Record<string, ExpectedJobSpec>;

export interface HydraJobsetState {
  errormsg?: null | string;
  fetcherrormsg?: null | string;
  lastcheckedtime?: null | number;
  starttime?: null | number;
  triggertime?: null | number;
}

export interface StatusDecision {
  builds: Record<string, NormalizedBuild>;
  description: string;
  eval_id: null | number;
  failed: string[];
  mismatched: string[];
  missing: string[];
  rev: string;
  state: "error" | "failure" | "pending" | "success";
}

export interface WaitOptions {
  evalOnly?: boolean;
  expectedJobsPath?: string;
  hydraUrl: string;
  jobset: string;
  onProgress?: (message: string) => void;
  pollMs?: number;
  project: string;
  publicHydraUrl?: string;
  revision: string;
  timeoutMs?: number;
}

export interface WaitResult {
  decision: StatusDecision;
  target_url: string;
  watch_builds: WatchBuildTarget[];
}

export interface WatchBuildOptions {
  buildId: number;
  heartbeatMs?: number;
  hydraUrl: string;
  onLogLine?: (line: string) => void;
  onProgress?: (message: string) => void;
  onStreamStart?: () => void;
  pollMs?: number;
  publicHydraUrl?: string;
  timeoutMs?: number;
  wsUrl?: string;
}

export interface WatchBuildResult {
  buildStatus: null | number;
  drvPath: null | string;
  durationSeconds: null | number;
  failedSteps: HydraFailedStep[];
  finished: number;
  id: number;
  job: string;
  log: null | string;
  statusLabel: string;
  streamedLive: boolean;
  target_url: string;
}

export interface WatchBuildTarget {
  id: number;
  job: string;
}

const checkExpected = (
  byJob: Record<string, NormalizedBuild>,
  expectedJobs: ExpectedJobs | null | undefined,
): { mismatched: string[]; missing: string[] } => {
  if (expectedJobs === null || expectedJobs === undefined) {
    return { mismatched: [], missing: [] };
  }

  const names = Array.isArray(expectedJobs)
    ? expectedJobs
    : Object.keys(expectedJobs);
  const missing = names
    .filter((name) => byJob[name] === undefined)
    .toSorted(compareCodeUnit);

  if (Array.isArray(expectedJobs)) {
    return { mismatched: [], missing };
  }

  const expectedRecord = expectedJobs as Record<string, ExpectedJobSpec>;
  const mismatched: string[] = [];

  for (const job of Object.keys(expectedRecord).toSorted(compareCodeUnit)) {
    const actual = byJob[job];
    const spec = expectedRecord[job];
    if (actual === undefined || spec === undefined) continue;

    const isDrvMismatch =
      spec.drvPath !== undefined && actual.drvPath !== spec.drvPath;
    const isOutputMismatch =
      spec.outputs !== undefined &&
      !areRecordsEqual(actual.outputs, spec.outputs);

    if (isDrvMismatch || isOutputMismatch) mismatched.push(job);
  }

  return { mismatched, missing };
};

const summarizeStatus = (
  evaluationId: number,
  total: number,
  missing: readonly string[],
  mismatched: readonly string[],
  failed: readonly string[],
  pending: readonly string[],
): { description: string; state: "failure" | "pending" | "success" } => {
  if (
    total === 0 ||
    missing.length > 0 ||
    mismatched.length > 0 ||
    failed.length > 0
  ) {
    const reasons: string[] = [];
    if (missing.length > 0) reasons.push(`${missing.length} missing`);
    if (mismatched.length > 0) reasons.push(`${mismatched.length} mismatched`);
    if (failed.length > 0) reasons.push(`${failed.length} failed`);
    if (total === 0) reasons.push("0 jobs");

    return {
      description: `Hydra eval ${evaluationId}: ${reasons.join(", ")}`,
      state: "failure",
    };
  }

  const okCount = total - failed.length - pending.length;

  if (pending.length > 0) {
    return {
      description: `Hydra eval ${evaluationId}: ${okCount}/${total} succeeded, ${pending.length} pending`,
      state: "pending",
    };
  }

  return {
    description: `Hydra eval ${evaluationId}: ${okCount}/${total} succeeded`,
    state: "success",
  };
};

const expectedJobNames = (expectedJobs?: ExpectedJobs | null): string[] => {
  if (expectedJobs === null || expectedJobs === undefined) return [];
  const names = Array.isArray(expectedJobs)
    ? [...expectedJobs]
    : Object.keys(expectedJobs);
  return names.toSorted(compareCodeUnit);
};

// Deterministic, order- and duplicate-independent CI status decision.
export const decideStatus = (
  evaluations: readonly HydraEvaluation[],
  buildsByEvaluation: ReadonlyMap<number, readonly HydraBuild[]>,
  targetRevision: string,
  expectedJobs?: ExpectedJobs | null,
): StatusDecision => {
  const normalizedRevision = targetRevision.toLowerCase();
  const matchingIds = evaluations
    .filter(
      (evaluation) =>
        parseFlakeRevision(evaluation.flake) === normalizedRevision,
    )
    .map((evaluation) => evaluation.id);

  if (matchingIds.length === 0) {
    return {
      builds: {},
      description: `no Hydra eval matching rev ${normalizedRevision.slice(0, 12)}`,
      eval_id: null,
      failed: [],
      mismatched: [],
      missing: expectedJobNames(expectedJobs),
      rev: normalizedRevision,
      state: "failure",
    };
  }

  const evaluationId = Math.max(...matchingIds);
  const { byJob, conflicts } = indexBuilds(
    buildsByEvaluation.get(evaluationId) ?? [],
  );

  if (conflicts.length > 0) {
    return {
      builds: byJob,
      description: `conflicting Hydra builds for ${conflicts.join(", ")}`,
      eval_id: evaluationId,
      failed: [],
      mismatched: conflicts,
      missing: [],
      rev: normalizedRevision,
      state: "error",
    };
  }

  const { mismatched, missing } = checkExpected(byJob, expectedJobs);
  const jobNames = Object.keys(byJob).toSorted(compareCodeUnit);
  const failed = jobNames.filter((job) => {
    const build = byJob[job];
    return (
      build !== undefined && build.finished === 1 && build.buildStatus !== 0
    );
  });
  const pending = jobNames.filter((job) => byJob[job]?.finished !== 1);
  const { description, state } = summarizeStatus(
    evaluationId,
    jobNames.length,
    missing,
    mismatched,
    failed,
    pending,
  );

  return {
    builds: byJob,
    description,
    eval_id: evaluationId,
    failed,
    mismatched,
    missing,
    rev: normalizedRevision,
    state,
  };
};

const loadExpectedJobs = (filePath: string): ExpectedJobs => {
  const parsed: unknown = JSON.parse(readFileSync(filePath, "utf8"));

  if (Array.isArray(parsed)) {
    return parsed.filter((item): item is string => typeof item === "string");
  }

  if (isRecord(parsed)) {
    return parsed as Record<string, ExpectedJobSpec>;
  }

  throw new Error(`invalid expected-jobs JSON: ${filePath}`);
};

const fetchJobsetState = async (
  hydraBase: string,
  project: string,
  jobset: string,
): Promise<HydraJobsetState> => {
  const payload = await httpJson(`${hydraBase}/jobset/${project}/${jobset}`);
  return isRecord(payload) ? (payload as HydraJobsetState) : {};
};

const buildTargetUrl = (
  publicHydra: string,
  project: string,
  jobset: string,
  evaluationId: null | number,
): string =>
  evaluationId === null
    ? `${publicHydra}/jobset/${project}/${jobset}`
    : `${publicHydra}/eval/${evaluationId}`;

const inspectMissingEvaluation = (
  jobsetState: HydraJobsetState,
  startedAtSec: number,
  targetRevision: string,
  expectedJobs: ExpectedJobs | null,
): null | StatusDecision => {
  const isBusy =
    jobsetState.starttime !== null && jobsetState.starttime !== undefined;
  const isTriggered =
    jobsetState.triggertime !== null && jobsetState.triggertime !== undefined;
  if (isBusy || isTriggered) return null;

  const lastChecked = jobsetState.lastcheckedtime ?? 0;
  if (lastChecked < startedAtSec) return null;

  const errorText =
    (jobsetState.fetcherrormsg ?? "").trim() ||
    (jobsetState.errormsg ?? "").trim();
  const description =
    errorText === ""
      ? `Hydra checked jobset without producing eval for rev ${targetRevision.slice(0, 12)}`
      : `Hydra eval error: ${errorText.slice(0, 200)}`;

  return {
    builds: {},
    description,
    eval_id: null,
    failed: [],
    mismatched: [],
    missing: expectedJobNames(expectedJobs),
    rev: targetRevision,
    state: "failure",
  };
};

const selectWatchBuilds = (
  builds: readonly HydraBuild[],
  evalTimestamp: number,
): WatchBuildTarget[] =>
  builds
    .filter((build): build is HydraBuild & { job: string } => {
      if (typeof build.job !== "string" || build.job === "") return false;
      if (build.finished !== 1 || build.buildstatus !== 0) return true;
      return evalTimestamp > 0 && (build.timestamp ?? 0) >= evalTimestamp;
    })
    .map((build) => ({ id: build.id, job: build.job }))
    .toSorted((left, right) => compareCodeUnit(left.job, right.job));

const BUILD_STATUS_LABELS: Record<number, string> = {
  0: "succeeded",
  1: "failed",
  2: "dependency failed",
  3: "aborted",
  4: "cancelled",
  6: "failed with output",
  7: "timed out",
  9: "unsupported system/features",
  10: "log limit exceeded",
  11: "output size limit exceeded",
  12: "non-deterministic",
};

const describeBuildStatus = (status: null | number): string =>
  status === null
    ? "unknown"
    : (BUILD_STATUS_LABELS[status] ?? `status ${status}`);

const resolveEvaluationStep = async (
  hydraBase: string,
  publicHydra: string,
  evaluations: readonly HydraEvaluation[],
  matching: readonly HydraEvaluation[],
  targetRevision: string,
  expectedJobs: ExpectedJobs | null,
  options: WaitOptions,
): Promise<null | WaitResult> => {
  let latest = matching[0];
  if (latest === undefined) return null;

  for (const entry of matching) {
    if (entry.id > latest.id) latest = entry;
  }

  const builds = await fetchEvaluationBuilds(hydraBase, latest.id);
  const decision = decideStatus(
    evaluations,
    new Map([[latest.id, builds]]),
    targetRevision,
    expectedJobs,
  );

  if (options.evalOnly === true || decision.state !== "pending") {
    return {
      decision,
      target_url: buildTargetUrl(
        publicHydra,
        options.project,
        options.jobset,
        decision.eval_id,
      ),
      watch_builds: selectWatchBuilds(builds, latest.timestamp ?? 0),
    };
  }

  return null;
};

export const waitForRevision = async (
  options: WaitOptions,
): Promise<WaitResult> => {
  const hydraBase = trimTrailingSlash(options.hydraUrl);
  const publicHydra = trimTrailingSlash(options.publicHydraUrl ?? hydraBase);
  const targetRevision = options.revision.toLowerCase();
  const expectedJobs =
    options.expectedJobsPath === undefined
      ? null
      : loadExpectedJobs(options.expectedJobsPath);
  const pollMs = options.pollMs ?? 10_000;
  const timeoutMs = options.timeoutMs ?? 10_800_000;
  const startedAtSec = Math.floor(Date.now() / 1000);
  const deadline = Date.now() + timeoutMs;
  let lastProgress = "";

  const emitProgress = (message: string): void => {
    if (message === lastProgress) return;
    lastProgress = message;
    options.onProgress?.(message);
  };

  const pollWithRetry = <T>(
    label: string,
    operation: () => Promise<T>,
  ): Promise<T> =>
    retryTransient(operation, {
      deadline,
      delayMs: () => pollMs,
      maxAttempts: MAX_TRANSIENT_POLL_ERRORS,
      onRetry: (attempt, error) => {
        emitProgress(
          `warning: transient error polling ${label} (${attempt}/${MAX_TRANSIENT_POLL_ERRORS}): ${formatErrorMessage(error)}`,
        );
      },
    });

  while (true) {
    const evaluations = await pollWithRetry("evals", () =>
      fetchJobsetEvaluations(hydraBase, options.project, options.jobset),
    );
    const matching = evaluations.filter(
      (entry) => parseFlakeRevision(entry.flake) === targetRevision,
    );

    if (matching.length > 0) {
      const resolved = await pollWithRetry("eval builds", () =>
        resolveEvaluationStep(
          hydraBase,
          publicHydra,
          evaluations,
          matching,
          targetRevision,
          expectedJobs,
          options,
        ),
      );

      if (resolved !== null) return resolved;
      emitProgress(
        `waiting for Hydra builds of ${options.project}:${options.jobset} @ ${targetRevision.slice(0, 12)}`,
      );
    } else {
      const jobsetState = await pollWithRetry("jobset state", () =>
        fetchJobsetState(hydraBase, options.project, options.jobset),
      );
      const failedEval = inspectMissingEvaluation(
        jobsetState,
        startedAtSec,
        targetRevision,
        expectedJobs,
      );

      if (failedEval !== null) {
        return {
          decision: failedEval,
          target_url: buildTargetUrl(
            publicHydra,
            options.project,
            options.jobset,
            null,
          ),
          watch_builds: [],
        };
      }

      emitProgress(
        `waiting for Hydra evaluation of ${options.project}:${options.jobset} @ ${targetRevision.slice(0, 12)}`,
      );
    }

    if (Date.now() >= deadline) {
      return {
        decision: {
          builds: {},
          description: `timed out waiting for Hydra rev ${targetRevision.slice(0, 12)}`,
          eval_id: null,
          failed: [],
          mismatched: [],
          missing: expectedJobNames(expectedJobs),
          rev: targetRevision,
          state: "error",
        },
        target_url: buildTargetUrl(
          publicHydra,
          options.project,
          options.jobset,
          null,
        ),
        watch_builds: [],
      };
    }

    await delay(pollMs);
  }
};

const formatRunningStep = (
  step: HydraRunningStep,
  isHeartbeat: boolean,
): string => {
  const hostNote = step.machine === null ? "" : ` on ${step.machine}`;
  const durationNote =
    isHeartbeat && step.duration !== null ? ` (${step.duration})` : "";
  const verb = isHeartbeat ? `still ${step.status}` : step.status;
  return `[step #${step.stepNumber}] ${verb}${hostNote}${durationNote}: ${step.target}`;
};

const signatureOfSteps = (steps: readonly HydraRunningStep[]): string =>
  steps
    .map(
      (step) =>
        `${step.stepNumber}:${step.machine ?? ""}:${step.status}:${step.target}`,
    )
    .join("|");

interface StepProgressState {
  lastEmitAt: number;
  lastSignature: string;
  startedAt: number;
}

const pollRunningProgress = async (
  hydraBase: string,
  buildId: number,
  targetUrl: string,
  heartbeatMs: number,
  state: StepProgressState,
  onProgress?: (message: string) => void,
): Promise<void> => {
  if (onProgress === undefined) return;

  let steps: HydraRunningStep[];

  try {
    steps = await fetchRunningSteps(hydraBase, buildId);
  } catch {
    return;
  }

  const now = Date.now();
  const signature = signatureOfSteps(steps);
  const hasChanged = signature !== state.lastSignature;
  const isHeartbeatDue = now - state.lastEmitAt >= heartbeatMs;

  if (!hasChanged && !isHeartbeatDue) return;

  state.lastSignature = signature;
  state.lastEmitAt = now;

  if (steps.length > 0) {
    for (const step of steps) {
      onProgress(formatRunningStep(step, !hasChanged));
    }

    return;
  }

  if (!isHeartbeatDue) return;

  const elapsedSeconds = Math.floor((now - state.startedAt) / 1000);
  onProgress(`queued in Hydra (${elapsedSeconds}s) — ${targetUrl}`);
};

const MAX_LOG_FETCH_ATTEMPTS = 3;
const MAX_TRANSIENT_POLL_ERRORS = 5;

const formatErrorMessage = (error: unknown): string =>
  error instanceof Error ? error.message : String(error);

interface RetryOptions {
  deadline?: number;
  delayMs: (attempt: number) => number;
  maxAttempts: number;
  onRetry: (attempt: number, error: unknown) => void;
}

const retryTransient = async <T>(
  operation: () => Promise<T>,
  options: RetryOptions,
): Promise<T> => {
  for (let attempt = 1; ; attempt += 1) {
    try {
      return await operation();
    } catch (error) {
      const isExpired =
        options.deadline !== undefined && Date.now() >= options.deadline;

      if (
        isExpired ||
        attempt >= options.maxAttempts ||
        !isTransientFetchError(error)
      ) {
        throw error;
      }

      options.onRetry(attempt, error);
      await delay(options.delayMs(attempt));
    }
  }
};

// Retry transient HTTP/socket errors (e.g. UND_ERR_SOCKET keep-alive closes)
// and degrade to fallback when reading post-finish logs or step details.
const runBestEffort = async <T>(
  operation: () => Promise<T>,
  fallback: T,
  retryDelayMs: number,
  warningLabel: string,
  onProgress?: (message: string) => void,
): Promise<T> => {
  try {
    return await retryTransient(operation, {
      delayMs: (attempt) => retryDelayMs * attempt,
      maxAttempts: MAX_LOG_FETCH_ATTEMPTS,
      onRetry: () => {
        // Only emit a warning if all attempts fail.
      },
    });
  } catch (error) {
    onProgress?.(
      `warning: failed to fetch ${warningLabel}: ${formatErrorMessage(error)}`,
    );
    return fallback;
  }
};

const finalizeFinishedBuild = async (
  hydraBase: string,
  targetUrl: string,
  build: HydraBuild,
  liveLog: LiveLogSession | null,
  retryDelayMs: number,
  onProgress?: (message: string) => void,
): Promise<WatchBuildResult> => {
  await liveLog?.waitForDrain(500);
  const streamedLive = liveLog?.hasReceivedOutput() ?? false;
  const buildStatus = build.buildstatus ?? null;
  const log = streamedLive
    ? null
    : await runBestEffort(
        () => fetchBuildLog(hydraBase, build.id),
        null,
        retryDelayMs,
        `log for build #${build.id}`,
        onProgress,
      );
  const failedSteps =
    !streamedLive && buildStatus !== 0 && log === null
      ? await runBestEffort(
          () => fetchFailedSteps(hydraBase, build.id),
          [],
          retryDelayMs,
          `step details for build #${build.id}`,
          onProgress,
        )
      : [];
  const durationSeconds =
    typeof build.starttime === "number" &&
    typeof build.stoptime === "number" &&
    build.stoptime >= build.starttime
      ? build.stoptime - build.starttime
      : null;

  return {
    buildStatus,
    drvPath: build.drvpath ?? null,
    durationSeconds,
    failedSteps,
    finished: 1,
    id: build.id,
    job: build.job ?? String(build.id),
    log,
    statusLabel: describeBuildStatus(buildStatus),
    streamedLive,
    target_url: targetUrl,
  };
};

const fetchBuildWithRetry = (
  hydraBase: string,
  buildId: number,
  deadline: number,
  pollMs: number,
  onProgress?: (message: string) => void,
): Promise<HydraBuild> =>
  retryTransient(() => fetchBuild(hydraBase, buildId), {
    deadline,
    delayMs: () => pollMs,
    maxAttempts: MAX_TRANSIENT_POLL_ERRORS,
    onRetry: (attempt, error) => {
      onProgress?.(
        `warning: transient error polling build #${buildId} (${attempt}/${MAX_TRANSIENT_POLL_ERRORS}): ${formatErrorMessage(error)}`,
      );
    },
  });

export const watchBuild = async (
  options: WatchBuildOptions,
): Promise<WatchBuildResult> => {
  const hydraBase = trimTrailingSlash(options.hydraUrl);
  const publicHydra = trimTrailingSlash(options.publicHydraUrl ?? hydraBase);
  const pollMs = options.pollMs ?? 5000;
  const heartbeatMs = options.heartbeatMs ?? 30_000;
  const timeoutMs = options.timeoutMs ?? 10_800_000;
  const startedAt = Date.now();
  const deadline = startedAt + timeoutMs;
  const targetUrl = `${publicHydra}/build/${options.buildId}`;
  let hasLoggedWait = false;
  const progressState: StepProgressState = {
    lastEmitAt: startedAt,
    lastSignature: "",
    startedAt,
  };
  const liveLog =
    options.wsUrl === undefined || options.onLogLine === undefined
      ? null
      : openLiveLog({
          buildId: options.buildId,
          onLogLine: options.onLogLine,
          ...(options.onStreamStart !== undefined && {
            onStreamStart: options.onStreamStart,
          }),
          wsUrl: options.wsUrl,
        });

  try {
    while (true) {
      const build = await fetchBuildWithRetry(
        hydraBase,
        options.buildId,
        deadline,
        pollMs,
        options.onProgress,
      );

      if (build.finished === 1) {
        return await finalizeFinishedBuild(
          hydraBase,
          targetUrl,
          build,
          liveLog,
          Math.min(pollMs, 500),
          options.onProgress,
        );
      }

      if (!hasLoggedWait) {
        hasLoggedWait = true;
        options.onProgress?.(
          `watching Hydra build #${options.buildId} (${build.job ?? "unknown"}) — ${targetUrl}`,
        );
      }

      liveLog?.requestStart();

      if (!(liveLog?.isStreaming() ?? false)) {
        await pollRunningProgress(
          hydraBase,
          options.buildId,
          targetUrl,
          heartbeatMs,
          progressState,
          options.onProgress,
        );
      }

      if (Date.now() >= deadline) {
        return {
          buildStatus: null,
          drvPath: build.drvpath ?? null,
          durationSeconds: null,
          failedSteps: [],
          finished: 0,
          id: build.id,
          job: build.job ?? String(build.id),
          log: null,
          statusLabel: "timed out waiting for Hydra build",
          streamedLive: liveLog?.hasReceivedOutput() ?? false,
          target_url: targetUrl,
        };
      }

      await delay(pollMs);
    }
  } finally {
    liveLog?.close();
  }
};
