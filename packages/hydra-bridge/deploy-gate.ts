// Pure Hydra CD deploy gate (separate from HTTP fetching):
// - Verifies exact repository + 40-hex revision attribution
// - Rejects missing, stale, ambiguous, malformed, or conflicting Hydra evals
// - Requires every non-host job on that SHA (checks) to succeed
// - Requires succeeded nixos-<host> + deploy-<host> with exact drv/out parity
// - Requires `nix store verify` of the signed closure in the cache
// - Evaluates each host independently for mixed host success / failure isolation

import { execFile } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { promisify } from "node:util";

import {
  areRecordsEqual,
  assertHttpUrl,
  compareCodeUnit,
  fetchEvaluationBuilds,
  fetchJobsetEvaluations,
  type HydraBuild,
  type HydraEvaluation,
  indexBuilds,
  type IndexedBuilds,
  isRecord,
  type NormalizedBuild,
  parseFlakeRevision,
  trimTrailingSlash,
} from "./hydra.ts";

const execFileAsync = promisify(execFile);

export interface CacheVerifyResult {
  ok: boolean;
  reason: null | string;
}

export interface DecideDeployInput {
  buildsByEvaluation: ReadonlyMap<number, readonly HydraBuild[]>;
  cacheByHost: Readonly<Record<string, CacheVerifyResult>>;
  evaluations: readonly HydraEvaluation[];
  expectedByHost: Readonly<Record<string, ExpectedHostPaths>>;
  expectedChecks?: readonly string[];
  hosts: readonly string[];
  repository: string;
  revision: string;
}

export interface DeployRunResult {
  hosts: Record<string, HostDeployDecision>;
  repository: string;
  revision: string;
}

export interface ExpectedHostPaths {
  systemDrvPath: string;
  systemOutPath: string;
  wrapperDrvPath: string;
  wrapperOutPath: string;
}

export interface HostDeployDecision {
  drvPath: null | string;
  evalId: null | number;
  ok: boolean;
  reason: null | string;
  toplevel: null | string;
  wrapper: null | string;
  wrapperDrvPath: null | string;
}

export interface ResolveDeployOptions {
  cacheUrl: string;
  expectedChecksPath?: string;
  expectedHostsPath: string;
  hosts: readonly string[];
  hydraUrl: string;
  jobsets: readonly string[];
  outputPath?: string;
  project: string;
  repository: string;
  revision: string;
  trustedPublicKeys: readonly string[];
}

const REVISION_RE = /^[0-9a-f]{40}$/i;
const STORE_PREFIX = "/nix/store/";
const VERIFY_TIMEOUT_MS = 180_000;
const VERIFY_MAX_BUFFER = 32 * 1024 * 1024;

const failHost = (
  reason: string,
  evalId: null | number = null,
): HostDeployDecision => ({
  drvPath: null,
  evalId,
  ok: false,
  reason,
  toplevel: null,
  wrapper: null,
  wrapperDrvPath: null,
});

export const normalizeRepository = (raw: string): string => {
  let cleaned = raw.trim();
  while (cleaned.startsWith("/")) cleaned = cleaned.slice(1);
  while (cleaned.endsWith("/")) cleaned = cleaned.slice(0, -1);
  if (cleaned.endsWith(".git")) cleaned = cleaned.slice(0, -4);
  return cleaned;
};

export const parseFlakeRepository = (
  flakeUri: null | string | undefined,
): null | string => {
  if (typeof flakeUri !== "string" || flakeUri === "") return null;

  try {
    const parsed = new URL(flakeUri);
    const repository = normalizeRepository(parsed.pathname);
    return repository === "" ? null : repository;
  } catch {
    return null;
  }
};

const matchedStorePath = (stderr: string, marker: string): null | string => {
  const pattern = new RegExp(
    String.raw`path '(\/nix\/store\/[^']+)' is ${marker}`,
  );
  return pattern.exec(stderr)?.[1] ?? null;
};

// Maps `nix store verify` stderr into the CD gate's stable reason strings.
export const cacheFailureReason = (stderr: string, status: number): string => {
  const untrusted = matchedStorePath(stderr, "untrusted");

  if (untrusted !== null) {
    return `invalid or untrusted signature for ${untrusted}`;
  }

  const missing = matchedStorePath(stderr, "not valid");
  if (missing !== null) return `missing cached narinfo for ${missing}`;

  if (stderr.includes("key is corrupt")) {
    return "no valid trusted public keys configured";
  }

  const errorLine = stderr
    .split("\n")
    .map((line) => line.trim())
    .find((line) => line.startsWith("error:"));
  return errorLine ?? `cache verification failed (exit ${status})`;
};

const commandFailure = (
  error: unknown,
): { reason: string; status: number; stderr: string } => {
  if (typeof error !== "object" || error === null) {
    return { reason: "", status: 1, stderr: "" };
  }

  const code = "code" in error ? error.code : undefined;

  if (code === "ENOENT") {
    return {
      reason: "nix is not available for cache verification",
      status: 1,
      stderr: "",
    };
  }

  let stderr = "";

  if ("stderr" in error && typeof error.stderr === "string") {
    stderr = error.stderr;
  } else if ("stderr" in error && error.stderr instanceof Uint8Array) {
    stderr = Buffer.from(error.stderr).toString("utf8");
  }

  return {
    reason: "",
    status: typeof code === "number" ? code : 1,
    stderr,
  };
};

export const verifyCacheClosure = async (
  cacheUrl: string,
  roots: readonly string[],
  trustedPublicKeys: readonly string[],
): Promise<CacheVerifyResult> => {
  assertHttpUrl(cacheUrl);
  const keys = trustedPublicKeys
    .map((key) => key.trim())
    .filter((key) => key !== "");

  if (keys.length === 0) {
    return { ok: false, reason: "no valid trusted public keys configured" };
  }

  try {
    await execFileAsync(
      "nix",
      [
        "--extra-experimental-features",
        "nix-command",
        "store",
        "verify",
        "--store",
        cacheUrl,
        "--eval-store",
        cacheUrl,
        "--recursive",
        "--no-contents",
        "--sigs-needed",
        "1",
        "--quiet",
        "--option",
        "narinfo-cache-negative-ttl",
        "0",
        "--option",
        "substituters",
        "",
        "--option",
        "extra-substituters",
        "",
        "--option",
        "builders",
        "",
        "--option",
        "max-jobs",
        "0",
        "--option",
        "trusted-public-keys",
        keys.join(" "),
        "--option",
        "extra-trusted-public-keys",
        "",
        "--",
        ...roots,
      ],
      {
        encoding: "utf8",
        maxBuffer: VERIFY_MAX_BUFFER,
        timeout: VERIFY_TIMEOUT_MS,
      },
    );
    return { ok: true, reason: null };
  } catch (error: unknown) {
    const failed = commandFailure(error);
    return {
      ok: false,
      reason:
        failed.reason === ""
          ? cacheFailureReason(failed.stderr, failed.status)
          : failed.reason,
    };
  }
};

const areBuildsEquivalent = (
  left: NormalizedBuild | undefined,
  right: NormalizedBuild | undefined,
): boolean => {
  return left === undefined || right === undefined
    ? left === right
    : left.drvPath === right.drvPath &&
        left.finished === right.finished &&
        left.buildStatus === right.buildStatus &&
        areRecordsEqual(left.outputs, right.outputs);
};

const isExpectedHostValid = (
  expected: ExpectedHostPaths | undefined,
): expected is ExpectedHostPaths =>
  expected !== undefined &&
  expected.systemDrvPath.startsWith(STORE_PREFIX) &&
  expected.systemOutPath.startsWith(STORE_PREFIX) &&
  expected.wrapperDrvPath.startsWith(STORE_PREFIX) &&
  expected.wrapperOutPath.startsWith(STORE_PREFIX);

interface ResolvedHostBuilds {
  error: null | string;
  evalId: number;
  systemBuild: NormalizedBuild | undefined;
  wrapperBuild: NormalizedBuild | undefined;
}

const resolveConsistentHostBuilds = (
  host: string,
  matchingIds: readonly number[],
  indexedByEvaluation: ReadonlyMap<number, IndexedBuilds>,
): ResolvedHostBuilds => {
  const systemJob = `nixos-${host}`;
  const wrapperJob = `deploy-${host}`;
  const canonicalId = matchingIds[0] ?? 0;
  let canonicalSystem: NormalizedBuild | undefined;
  let canonicalWrapper: NormalizedBuild | undefined;

  for (const [index, evaluationId] of matchingIds.entries()) {
    const indexed = indexedByEvaluation.get(evaluationId) ?? {
      byJob: {},
      conflicts: [],
    };

    if (
      indexed.conflicts.includes(systemJob) ||
      indexed.conflicts.includes(wrapperJob)
    ) {
      return {
        error: `conflicting Hydra builds for ${host} in eval ${evaluationId}`,
        evalId: evaluationId,
        systemBuild: undefined,
        wrapperBuild: undefined,
      };
    }

    const currentSystem = indexed.byJob[systemJob];
    const currentWrapper = indexed.byJob[wrapperJob];

    if (index === 0) {
      canonicalSystem = currentSystem;
      canonicalWrapper = currentWrapper;
      continue;
    }

    if (
      !areBuildsEquivalent(canonicalSystem, currentSystem) ||
      !areBuildsEquivalent(canonicalWrapper, currentWrapper)
    ) {
      return {
        error: `ambiguous Hydra evaluations for ${host} (evals ${canonicalId} and ${evaluationId} disagree)`,
        evalId: canonicalId,
        systemBuild: undefined,
        wrapperBuild: undefined,
      };
    }
  }

  return {
    error: null,
    evalId: canonicalId,
    systemBuild: canonicalSystem,
    wrapperBuild: canonicalWrapper,
  };
};

const EMPTY_INDEXED: IndexedBuilds = { byJob: {}, conflicts: [] };

const isHostJob = (job: string): boolean =>
  job.startsWith("nixos-") || job.startsWith("deploy-");

interface CheckGateResult {
  error: null | string;
  evalId: null | number;
}

const collectCheckJobs = (
  matchingIds: readonly number[],
  indexedByEvaluation: ReadonlyMap<number, IndexedBuilds>,
  expectedChecks: readonly string[] | undefined,
): string[] => {
  const jobs = new Set<string>();
  const declaredChecks = expectedChecks ?? [];

  for (const job of declaredChecks) {
    if (!isHostJob(job)) jobs.add(job);
  }

  for (const evaluationId of matchingIds) {
    const indexed = indexedByEvaluation.get(evaluationId) ?? EMPTY_INDEXED;

    for (const job of Object.keys(indexed.byJob)) {
      if (!isHostJob(job)) jobs.add(job);
    }

    for (const job of indexed.conflicts) {
      if (!isHostJob(job)) jobs.add(job);
    }
  }

  return [...jobs].toSorted(compareCodeUnit);
};

const checkBuildStatus = (
  job: string,
  evaluationId: number,
  build: NormalizedBuild | undefined,
): null | string => {
  if (build === undefined) {
    return `missing Hydra check ${job} in eval ${evaluationId}`;
  }

  if (build.finished !== 1) return `Hydra check ${job} is still pending`;

  if (build.buildStatus !== 0) {
    return `Hydra check ${job} failed (status ${String(build.buildStatus)})`;
  }

  return null;
};

const checkSingleEvalChecks = (
  evaluationId: number,
  indexed: IndexedBuilds,
  checkJobs: readonly string[],
  canonical: IndexedBuilds | undefined,
  canonicalId: number,
): CheckGateResult | null => {
  for (const job of indexed.conflicts) {
    if (!isHostJob(job)) {
      return {
        error: `conflicting Hydra check ${job} in eval ${evaluationId}`,
        evalId: evaluationId,
      };
    }
  }

  for (const job of checkJobs) {
    const build = indexed.byJob[job];
    const statusIssue = checkBuildStatus(job, evaluationId, build);

    if (statusIssue !== null) {
      return { error: statusIssue, evalId: evaluationId };
    }

    if (
      canonical !== undefined &&
      !areBuildsEquivalent(canonical.byJob[job], build)
    ) {
      return {
        error: `ambiguous Hydra check ${job} (evals ${canonicalId} and ${evaluationId} disagree)`,
        evalId: canonicalId,
      };
    }
  }

  return null;
};

const evaluateEvalChecks = (
  matchingIds: readonly number[],
  indexedByEvaluation: ReadonlyMap<number, IndexedBuilds>,
  expectedChecks: readonly string[] | undefined,
): CheckGateResult => {
  if (matchingIds.length === 0) return { error: null, evalId: null };

  const canonicalId = matchingIds[0] ?? 0;

  if (
    expectedChecks !== undefined &&
    expectedChecks.every((job) => isHostJob(job))
  ) {
    return {
      error: "no Hydra check jobs declared in expected checks",
      evalId: canonicalId,
    };
  }

  const checkJobs = collectCheckJobs(
    matchingIds,
    indexedByEvaluation,
    expectedChecks,
  );

  if (checkJobs.length === 0) {
    return {
      error: "no Hydra check jobs present in matching evaluation",
      evalId: canonicalId,
    };
  }

  const canonical = indexedByEvaluation.get(canonicalId) ?? EMPTY_INDEXED;

  for (const [index, evaluationId] of matchingIds.entries()) {
    const indexed = indexedByEvaluation.get(evaluationId) ?? EMPTY_INDEXED;
    const failure = checkSingleEvalChecks(
      evaluationId,
      indexed,
      checkJobs,
      index === 0 ? undefined : canonical,
      canonicalId,
    );
    if (failure !== null) return failure;
  }

  return { error: null, evalId: canonicalId };
};

const checkBuildParity = (
  label: string,
  build: NormalizedBuild | undefined,
  expectedDrvPath: string,
  expectedOutPath: string,
): null | string => {
  if (build === undefined) return `missing Hydra job ${label}`;
  if (build.finished !== 1) return `Hydra job ${label} is still pending`;

  if (build.buildStatus !== 0) {
    return `Hydra job ${label} failed (status ${String(build.buildStatus)})`;
  }

  if (build.drvPath !== expectedDrvPath) {
    return `${label} drvPath mismatch (Hydra ${String(build.drvPath)} != checkout ${expectedDrvPath})`;
  }

  if (build.outputs["out"] !== expectedOutPath) {
    return `${label} outPath mismatch (Hydra ${String(build.outputs["out"])} != checkout ${expectedOutPath})`;
  }

  return null;
};

const cacheResultFor = (
  host: string,
  cacheByHost: Readonly<Record<string, CacheVerifyResult>>,
): CacheVerifyResult =>
  cacheByHost[host] ?? {
    ok: false,
    reason: "signed closure verification failed",
  };

const evaluateHost = (
  host: string,
  matchingIds: readonly number[],
  indexedByEvaluation: ReadonlyMap<number, IndexedBuilds>,
  checkGate: CheckGateResult,
  input: DecideDeployInput,
): HostDeployDecision => {
  const expected = input.expectedByHost[host];

  if (!isExpectedHostValid(expected)) {
    return failHost(`missing or malformed expected flake paths for ${host}`);
  }

  if (matchingIds.length === 0) {
    return failHost(
      `no Hydra eval matching ${input.repository}@${input.revision.slice(0, 12)}`,
    );
  }

  const resolved = resolveConsistentHostBuilds(
    host,
    matchingIds,
    indexedByEvaluation,
  );
  if (resolved.error !== null) return failHost(resolved.error, resolved.evalId);

  if (checkGate.error !== null) {
    return failHost(checkGate.error, checkGate.evalId);
  }

  const systemIssue = checkBuildParity(
    `nixos-${host}`,
    resolved.systemBuild,
    expected.systemDrvPath,
    expected.systemOutPath,
  );
  if (systemIssue !== null) return failHost(systemIssue, resolved.evalId);

  const wrapperIssue = checkBuildParity(
    `deploy-${host}`,
    resolved.wrapperBuild,
    expected.wrapperDrvPath,
    expected.wrapperOutPath,
  );
  if (wrapperIssue !== null) return failHost(wrapperIssue, resolved.evalId);

  const closure = cacheResultFor(host, input.cacheByHost);

  if (!closure.ok) {
    return failHost(
      closure.reason ?? "signed closure verification failed",
      resolved.evalId,
    );
  }

  return {
    drvPath: expected.systemDrvPath,
    evalId: resolved.evalId,
    ok: true,
    reason: null,
    toplevel: expected.systemOutPath,
    wrapper: expected.wrapperOutPath,
    wrapperDrvPath: expected.wrapperDrvPath,
  };
};

// Pure, order- and duplicate-independent CD authorization decision.
export const decideDeploy = (input: DecideDeployInput): DeployRunResult => {
  const normalizedRepository = normalizeRepository(input.repository);
  const normalizedRevision = input.revision.toLowerCase();
  const hostsResult: Record<string, HostDeployDecision> = {};

  if (normalizedRepository === "" || !REVISION_RE.test(normalizedRevision)) {
    for (const host of input.hosts) {
      hostsResult[host] = failHost("malformed repository or revision");
    }

    return {
      hosts: hostsResult,
      repository: normalizedRepository,
      revision: normalizedRevision,
    };
  }

  const matchingIdSet = new Set<number>();

  for (const evaluation of input.evaluations) {
    if (
      parseFlakeRevision(evaluation.flake) === normalizedRevision &&
      parseFlakeRepository(evaluation.flake) === normalizedRepository
    ) {
      matchingIdSet.add(evaluation.id);
    }
  }

  const matchingIds = [...matchingIdSet].toSorted(
    (left, right) => right - left,
  );
  const indexedByEvaluation = new Map<number, IndexedBuilds>();

  for (const evaluationId of matchingIds) {
    indexedByEvaluation.set(
      evaluationId,
      indexBuilds(input.buildsByEvaluation.get(evaluationId) ?? []),
    );
  }

  const checkGate = evaluateEvalChecks(
    matchingIds,
    indexedByEvaluation,
    input.expectedChecks,
  );

  for (const host of input.hosts) {
    hostsResult[host] = evaluateHost(
      host,
      matchingIds,
      indexedByEvaluation,
      checkGate,
      input,
    );
  }

  return {
    hosts: hostsResult,
    repository: normalizedRepository,
    revision: normalizedRevision,
  };
};

const loadExpectedHosts = (
  filePath: string,
): Record<string, ExpectedHostPaths> => {
  const parsed: unknown = JSON.parse(readFileSync(filePath, "utf8"));

  if (!isRecord(parsed)) {
    throw new Error(`invalid expected-hosts JSON: ${filePath}`);
  }

  return parsed as Record<string, ExpectedHostPaths>;
};

const loadExpectedChecks = (filePath: string): string[] => {
  const parsed: unknown = JSON.parse(readFileSync(filePath, "utf8"));

  if (
    !Array.isArray(parsed) ||
    !parsed.every((entry): entry is string => typeof entry === "string")
  ) {
    throw new Error(`invalid expected-checks JSON: ${filePath}`);
  }

  return parsed;
};

const hostCacheRoots = (expected: ExpectedHostPaths): string[] => [
  expected.systemOutPath,
  expected.wrapperOutPath,
  expected.systemDrvPath,
  expected.wrapperDrvPath,
];

export const resolveDeploy = async (
  options: ResolveDeployOptions,
): Promise<DeployRunResult> => {
  const hydraBase = trimTrailingSlash(options.hydraUrl);
  const expectedByHost = loadExpectedHosts(options.expectedHostsPath);
  const expectedChecks =
    options.expectedChecksPath === undefined
      ? undefined
      : loadExpectedChecks(options.expectedChecksPath);
  const normalizedRepository = normalizeRepository(options.repository);
  const normalizedRevision = options.revision.toLowerCase();
  const evaluations: HydraEvaluation[] = [];

  for (const jobset of options.jobsets) {
    const fetched = await fetchJobsetEvaluations(
      hydraBase,
      options.project,
      jobset,
    );
    evaluations.push(...fetched);
  }

  const buildsByEvaluation = new Map<number, HydraBuild[]>();

  for (const evaluation of evaluations) {
    if (
      parseFlakeRevision(evaluation.flake) !== normalizedRevision ||
      parseFlakeRepository(evaluation.flake) !== normalizedRepository ||
      buildsByEvaluation.has(evaluation.id)
    ) {
      continue;
    }

    buildsByEvaluation.set(
      evaluation.id,
      await fetchEvaluationBuilds(hydraBase, evaluation.id),
    );
  }

  const cacheByHost: Record<string, CacheVerifyResult> = {};

  for (const host of options.hosts) {
    const expected = expectedByHost[host];
    if (!isExpectedHostValid(expected)) continue;

    cacheByHost[host] = await verifyCacheClosure(
      options.cacheUrl,
      hostCacheRoots(expected),
      options.trustedPublicKeys,
    );
  }

  const result = decideDeploy({
    buildsByEvaluation,
    cacheByHost,
    evaluations,
    expectedByHost,
    ...(expectedChecks !== undefined && { expectedChecks }),
    hosts: options.hosts,
    repository: options.repository,
    revision: options.revision,
  });

  if (options.outputPath !== undefined) {
    writeFileSync(options.outputPath, `${JSON.stringify(result, null, 2)}\n`);
  }

  return result;
};
