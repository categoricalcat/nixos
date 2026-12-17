// Pure Hydra -> Forgejo commit status decision and HTTP reporter.

import { readFileSync } from "node:fs";
import { setTimeout as delay } from "node:timers/promises";

import {
  areRecordsEqual,
  compareCodeUnit,
  type ExpectedJobSpec,
  fetchEvaluationBuilds,
  fetchJobsetEvaluations,
  httpJson,
  type HydraBuild,
  type HydraEvaluation,
  indexBuilds,
  isRecord,
  type NormalizedBuild,
  parseFlakeRevision,
  readSecretFile,
  trimTrailingSlash,
} from "./hydra.ts";

export type ExpectedJobs = readonly string[] | Record<string, ExpectedJobSpec>;

export interface HydraJobsetState {
  errormsg?: null | string;
  fetcherrormsg?: null | string;
  lastcheckedtime?: null | number;
  starttime?: null | number;
  triggertime?: null | number;
}

export interface ReportStatusOptions {
  context: string;
  dryRun: boolean;
  expectedJobsPath?: string;
  forgejoUrl: string;
  hydraUrl: string;
  jobsets: readonly string[];
  limit: number;
  project: string;
  publicHydraUrl?: string;
  repository: string;
  revision?: string;
  tokenFile?: string;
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

const collectTargetRevisions = (
  evaluations: readonly HydraEvaluation[],
  limit: number,
  explicitRevision?: string,
): string[] => {
  if (explicitRevision !== undefined) return [explicitRevision.toLowerCase()];

  const unique: string[] = [];
  const seen = new Set<string>();

  for (const evaluation of evaluations.slice(0, limit)) {
    const revision = parseFlakeRevision(evaluation.flake);

    if (revision === null || seen.has(revision)) {
      continue;
    }

    seen.add(revision);
    unique.push(revision);
  }

  return unique;
};

const fetchBuildsForTargets = async (
  hydraBase: string,
  evaluations: readonly HydraEvaluation[],
  targetSet: ReadonlySet<string>,
): Promise<Map<number, HydraBuild[]>> => {
  const buildsByEvaluation = new Map<number, HydraBuild[]>();

  for (const evaluation of evaluations) {
    const revision = parseFlakeRevision(evaluation.flake);

    if (
      revision === null ||
      !targetSet.has(revision) ||
      buildsByEvaluation.has(evaluation.id)
    ) {
      continue;
    }

    buildsByEvaluation.set(
      evaluation.id,
      await fetchEvaluationBuilds(hydraBase, evaluation.id),
    );
  }

  return buildsByEvaluation;
};

const postForgejoStatus = async (
  forgejoBase: string,
  publicHydra: string,
  token: string,
  jobset: string,
  decision: StatusDecision,
  options: ReportStatusOptions,
): Promise<void> => {
  const targetUrl =
    decision.eval_id === null
      ? `${publicHydra}/jobset/${options.project}/${jobset}`
      : `${publicHydra}/eval/${decision.eval_id}`;
  await httpJson(
    `${forgejoBase}/api/v1/repos/${options.repository}/statuses/${decision.rev}`,
    {
      body: {
        context: options.context,
        description: decision.description.slice(0, 140),
        state: decision.state,
        target_url: targetUrl,
      },
      headers: { Authorization: `token ${token}` },
      method: "POST",
    },
  );
};

export const reportStatus = async (
  options: ReportStatusOptions,
): Promise<StatusDecision[]> => {
  const hydraBase = trimTrailingSlash(options.hydraUrl);
  const forgejoBase = trimTrailingSlash(options.forgejoUrl);
  const publicHydra = trimTrailingSlash(options.publicHydraUrl ?? hydraBase);
  const expectedJobs =
    options.expectedJobsPath === undefined
      ? null
      : loadExpectedJobs(options.expectedJobsPath);
  const token =
    options.tokenFile === undefined || options.dryRun
      ? ""
      : readSecretFile(options.tokenFile);
  const results: StatusDecision[] = [];

  for (const jobset of options.jobsets) {
    const evaluations = await fetchJobsetEvaluations(
      hydraBase,
      options.project,
      jobset,
    );
    const targetRevisions = collectTargetRevisions(
      evaluations,
      options.limit,
      options.revision,
    );
    const buildsByEvaluation = await fetchBuildsForTargets(
      hydraBase,
      evaluations,
      new Set(targetRevisions),
    );

    for (const revision of targetRevisions) {
      const decision = decideStatus(
        evaluations,
        buildsByEvaluation,
        revision,
        expectedJobs,
      );
      results.push(decision);
      if (options.dryRun) continue;

      await postForgejoStatus(
        forgejoBase,
        publicHydra,
        token,
        jobset,
        decision,
        options,
      );
    }
  }

  return results;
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

  while (true) {
    const evaluations = await fetchJobsetEvaluations(
      hydraBase,
      options.project,
      options.jobset,
    );
    const matching = evaluations.filter(
      (entry) => parseFlakeRevision(entry.flake) === targetRevision,
    );

    if (matching.length > 0) {
      const latestId = Math.max(...matching.map((entry) => entry.id));
      const builds = await fetchEvaluationBuilds(hydraBase, latestId);
      const decision = decideStatus(
        evaluations,
        new Map([[latestId, builds]]),
        targetRevision,
        expectedJobs,
      );

      if (decision.state !== "pending") {
        return {
          decision,
          target_url: buildTargetUrl(
            publicHydra,
            options.project,
            options.jobset,
            decision.eval_id,
          ),
        };
      }

      emitProgress(decision.description);
    } else {
      const jobsetState = await fetchJobsetState(
        hydraBase,
        options.project,
        options.jobset,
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
      };
    }

    await delay(pollMs);
  }
};
