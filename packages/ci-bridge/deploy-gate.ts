// Pure CD deploy gate against the isolated Harmonia cache ledger:
// - Verifies exact repository + 40-hex revision attribution
// - Rejects missing, stale, ambiguous, malformed, or conflicting ledger runs
// - Requires every non-host job on that SHA (checks) to succeed
// - Requires succeeded nixos-<host> + deploy-<host> with exact drv/out parity
// - Requires `nix store verify` of the signed closure in the cache
// - Evaluates each host independently for mixed host success / failure isolation

import { execFile } from "node:child_process";
import { readFileSync } from "node:fs";
import { promisify } from "node:util";

import { writeFileAtomic } from "../ts-lib/fs.ts";
import { isRecord } from "../ts-lib/guards.ts";
import { stringifyJson } from "../ts-lib/json.ts";
import { fromPromise, Result } from "../ts-lib/outcome.ts";
import { compareCodeUnit } from "../ts-lib/strings.ts";
import {
  areRecordsEqual,
  assertHttpUrl,
  DEPLOY_JOB_PREFIX,
  isHostJob,
  type LedgerJobRecord,
  type LedgerRunRecord,
  NIXOS_JOB_PREFIX,
  normalizeRepository,
  REVISION_RE,
  STORE_PREFIX,
} from "./common.ts";
import { parseLedger } from "./publish.ts";

const execFileAsync = promisify(execFile);

export interface CacheVerifyResult {
  ok: boolean;
  reason: null | string;
}

export interface DecideDeployInput {
  cacheByHost: Readonly<Record<string, CacheVerifyResult>>;
  expectedByHost: Readonly<Record<string, ExpectedHostPaths>>;
  expectedChecks?: readonly string[];
  hosts: readonly string[];
  repository: string;
  revision: string;
  runs: readonly LedgerRunRecord[];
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
  ok: boolean;
  reason: null | string;
  runId: null | string;
  toplevel: null | string;
  wrapper: null | string;
  wrapperDrvPath: null | string;
}

export interface ResolveDeployOptions {
  cacheUrl: string;
  expectedChecksPath?: string;
  expectedHostsPath: string;
  hosts: readonly string[];
  ledgerPath: string;
  outputPath?: string;
  repository: string;
  revision: string;
  trustedPublicKeys: readonly string[];
}

const VERIFY_TIMEOUT_MS = 180_000;
const VERIFY_MAX_BUFFER = 32 * 1024 * 1024;

const failHost = (
  reason: string,
  runId: null | string = null,
): HostDeployDecision => ({
  drvPath: null,
  ok: false,
  reason,
  runId,
  toplevel: null,
  wrapper: null,
  wrapperDrvPath: null,
});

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

  const outcome = await fromPromise(
    execFileAsync(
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
    ),
  );

  if (Result.isSuccess(outcome)) return { ok: true, reason: null };

  const failed = commandFailure(outcome.failure);
  return {
    ok: false,
    reason:
      failed.reason === ""
        ? cacheFailureReason(failed.stderr, failed.status)
        : failed.reason,
  };
};

const areJobsEquivalent = (
  left: LedgerJobRecord | undefined,
  right: LedgerJobRecord | undefined,
): boolean => {
  return left === undefined || right === undefined
    ? left === right
    : left.drvPath === right.drvPath &&
        left.status === right.status &&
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

const compareMatchingRuns = (
  left: LedgerRunRecord,
  right: LedgerRunRecord,
): number => {
  const timeOrder = compareCodeUnit(right.finishedAt, left.finishedAt);
  if (timeOrder !== 0) return timeOrder;

  const idOrder = compareCodeUnit(right.runId, left.runId);
  return idOrder === 0 ? compareCodeUnit(left.branch, right.branch) : idOrder;
};

interface ResolvedHostJobs {
  error: null | string;
  runId: string;
  systemJob: LedgerJobRecord | undefined;
  wrapperJob: LedgerJobRecord | undefined;
}

const resolveConsistentHostJobs = (
  host: string,
  matchingRuns: readonly LedgerRunRecord[],
): ResolvedHostJobs => {
  const systemName = `${NIXOS_JOB_PREFIX}${host}`;
  const wrapperName = `${DEPLOY_JOB_PREFIX}${host}`;
  const canonicalRun = matchingRuns[0];
  const canonicalId = canonicalRun?.runId ?? "";
  let canonicalSystem: LedgerJobRecord | undefined;
  let canonicalWrapper: LedgerJobRecord | undefined;

  for (const [index, run] of matchingRuns.entries()) {
    const currentSystem = run.jobs[systemName];
    const currentWrapper = run.jobs[wrapperName];

    if (index === 0) {
      canonicalSystem = currentSystem;
      canonicalWrapper = currentWrapper;
      continue;
    }

    if (
      !areJobsEquivalent(canonicalSystem, currentSystem) ||
      !areJobsEquivalent(canonicalWrapper, currentWrapper)
    ) {
      return {
        error: `ambiguous CI runs for ${host} (runs ${canonicalId} and ${run.runId} disagree)`,
        runId: canonicalId,
        systemJob: undefined,
        wrapperJob: undefined,
      };
    }
  }

  return {
    error: null,
    runId: canonicalId,
    systemJob: canonicalSystem,
    wrapperJob: canonicalWrapper,
  };
};

interface CheckGateResult {
  error: null | string;
  runId: null | string;
}

const collectCheckJobs = (
  matchingRuns: readonly LedgerRunRecord[],
  expectedChecks: readonly string[] | undefined,
): string[] => {
  const jobs = new Set<string>();
  const declaredChecks = expectedChecks ?? [];

  for (const job of declaredChecks) {
    if (!isHostJob(job)) jobs.add(job);
  }

  for (const run of matchingRuns) {
    for (const job of Object.keys(run.jobs)) {
      if (!isHostJob(job)) jobs.add(job);
    }
  }

  return [...jobs].toSorted(compareCodeUnit);
};

const checkJobStatus = (
  job: string,
  runId: string,
  record: LedgerJobRecord | undefined,
): null | string => {
  if (record === undefined || record.status === "missing") {
    return `missing CI check ${job} in run ${runId}`;
  }

  if (record.status !== "ok") {
    return `CI check ${job} failed (status ${record.status})`;
  }

  return null;
};

const evaluateRunChecks = (
  matchingRuns: readonly LedgerRunRecord[],
  expectedChecks: readonly string[] | undefined,
): CheckGateResult => {
  const canonicalRun = matchingRuns[0];
  if (canonicalRun === undefined) return { error: null, runId: null };

  if (
    expectedChecks !== undefined &&
    expectedChecks.every((job) => isHostJob(job))
  ) {
    return {
      error: "no CI check jobs declared in expected checks",
      runId: canonicalRun.runId,
    };
  }

  const checkJobs = collectCheckJobs(matchingRuns, expectedChecks);

  if (checkJobs.length === 0) {
    return {
      error: "no CI check jobs present in matching run",
      runId: canonicalRun.runId,
    };
  }

  for (const [index, run] of matchingRuns.entries()) {
    for (const job of checkJobs) {
      const record = run.jobs[job];
      const statusIssue = checkJobStatus(job, run.runId, record);

      if (statusIssue !== null) {
        return { error: statusIssue, runId: run.runId };
      }

      if (index > 0 && !areJobsEquivalent(canonicalRun.jobs[job], record)) {
        return {
          error: `ambiguous CI check ${job} (runs ${canonicalRun.runId} and ${run.runId} disagree)`,
          runId: canonicalRun.runId,
        };
      }
    }
  }

  return { error: null, runId: canonicalRun.runId };
};

const checkJobParity = (
  label: string,
  record: LedgerJobRecord | undefined,
  expectedDrvPath: string,
  expectedOutPath: string,
): null | string => {
  if (record === undefined || record.status === "missing") {
    return `missing CI job ${label}`;
  }

  if (record.status !== "ok") {
    return `CI job ${label} failed (status ${record.status})`;
  }

  if (record.drvPath !== expectedDrvPath) {
    return `${label} drvPath mismatch (CI ${record.drvPath} != checkout ${expectedDrvPath})`;
  }

  if (record.outputs["out"] !== expectedOutPath) {
    return `${label} outPath mismatch (CI ${String(record.outputs["out"])} != checkout ${expectedOutPath})`;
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
  matchingRuns: readonly LedgerRunRecord[],
  checkGate: CheckGateResult,
  input: DecideDeployInput,
): HostDeployDecision => {
  const expected = input.expectedByHost[host];

  if (!isExpectedHostValid(expected)) {
    return failHost(`missing or malformed expected flake paths for ${host}`);
  }

  if (matchingRuns.length === 0) {
    return failHost(
      `no CI run matching ${input.repository}@${input.revision.slice(0, 12)}`,
    );
  }

  const resolved = resolveConsistentHostJobs(host, matchingRuns);
  if (resolved.error !== null) return failHost(resolved.error, resolved.runId);

  if (checkGate.error !== null) {
    return failHost(checkGate.error, checkGate.runId);
  }

  const systemIssue = checkJobParity(
    `${NIXOS_JOB_PREFIX}${host}`,
    resolved.systemJob,
    expected.systemDrvPath,
    expected.systemOutPath,
  );

  if (systemIssue !== null) return failHost(systemIssue, resolved.runId);

  const wrapperIssue = checkJobParity(
    `${DEPLOY_JOB_PREFIX}${host}`,
    resolved.wrapperJob,
    expected.wrapperDrvPath,
    expected.wrapperOutPath,
  );

  if (wrapperIssue !== null) return failHost(wrapperIssue, resolved.runId);

  const closure = cacheResultFor(host, input.cacheByHost);

  if (!closure.ok) {
    return failHost(
      closure.reason ?? "signed closure verification failed",
      resolved.runId,
    );
  }

  return {
    drvPath: expected.systemDrvPath,
    ok: true,
    reason: null,
    runId: resolved.runId,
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

  const matchingRuns = input.runs
    .filter(
      (run) =>
        normalizeRepository(run.repository) === normalizedRepository &&
        run.revision.toLowerCase() === normalizedRevision,
    )
    .toSorted(compareMatchingRuns);

  const checkGate = evaluateRunChecks(matchingRuns, input.expectedChecks);

  for (const host of input.hosts) {
    hostsResult[host] = evaluateHost(host, matchingRuns, checkGate, input);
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
  const expectedByHost = loadExpectedHosts(options.expectedHostsPath);

  const expectedChecks =
    options.expectedChecksPath === undefined
      ? undefined
      : loadExpectedChecks(options.expectedChecksPath);

  const ledger = parseLedger(
    readFileSync(options.ledgerPath, "utf8"),
    options.ledgerPath,
  );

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
    cacheByHost,
    expectedByHost,
    ...(expectedChecks !== undefined && { expectedChecks }),
    hosts: options.hosts,
    repository: options.repository,
    revision: options.revision,
    runs: ledger.runs,
  });

  if (options.outputPath !== undefined) {
    writeFileAtomic(options.outputPath, stringifyJson(result));
  }

  return result;
};
