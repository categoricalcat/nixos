// CLI entrypoint for hydra-bridge:
// - sync-jobsets: declaratively reconcile Hydra project and branch jobsets
// - trigger: manually trigger an allowed branch jobset
// - report: evaluate exact-SHA Hydra builds and post Forgejo commit status
// - init-cache: ensure empty isolated Harmonia SQLite schema exists
// - sync-cache: index retained Hydra closures into isolated Harmonia DB

import { parseArgs } from "node:util";

import { initEmptyCacheDatabase, syncCache } from "./cache.ts";
import { resolveDeploy } from "./deploy-gate.ts";
import { readSecretFile, syncJobsets, triggerJobset } from "./hydra.ts";
import {
  reportStatus,
  waitForRevision,
  watchBuild,
  type WatchBuildResult,
} from "./status.ts";

class UsageError extends Error {}

const requireString = (
  values: Record<string, boolean | string | string[] | undefined>,
  name: string,
): string => {
  const value = values[name];

  if (typeof value !== "string" || value === "") {
    throw new UsageError(`missing required option --${name}`);
  }

  return value;
};

const optionalString = (
  values: Record<string, boolean | string | string[] | undefined>,
  name: string,
): string | undefined => {
  const value = values[name];
  return typeof value === "string" && value !== "" ? value : undefined;
};

const parseInteger = (raw: string | undefined, fallback: number): number => {
  if (raw === undefined) return fallback;
  const parsed = Number(raw);

  if (!Number.isSafeInteger(parsed) || parsed < 0) {
    throw new UsageError(`expected non-negative integer, got '${raw}'`);
  }

  return parsed;
};

const splitList = (raw: string | undefined, fallback: string[]): string[] => {
  return raw === undefined || raw === ""
    ? fallback
    : raw
        .split(",")
        .map((entry) => entry.trim())
        .filter((entry) => entry !== "");
};

const runSyncJobsets = async (arguments_: readonly string[]): Promise<void> => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      branches: { type: "string" },
      "check-interval": { type: "string" },
      "display-name": { type: "string" },
      "hydra-url": { type: "string" },
      "keep-nr": { type: "string" },
      "password-file": { type: "string" },
      project: { type: "string" },
      "repo-url": { type: "string" },
      "wait-seconds": { type: "string" },
    },
    strict: true,
  });
  const displayName = optionalString(values, "display-name");
  await syncJobsets({
    branches: splitList(optionalString(values, "branches"), [
      "main",
      "develop",
    ]),
    checkInterval: parseInteger(optionalString(values, "check-interval"), 0),
    ...(displayName !== undefined && { displayName }),
    hydraUrl: requireString(values, "hydra-url"),
    keepNumber: parseInteger(optionalString(values, "keep-nr"), 3),
    password: readSecretFile(requireString(values, "password-file")),
    project: requireString(values, "project"),
    repositoryUrl: requireString(values, "repo-url"),
    waitSeconds: parseInteger(optionalString(values, "wait-seconds"), 30),
  });
};

const runTrigger = async (arguments_: readonly string[]): Promise<void> => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      "allowed-branches": { type: "string" },
      branch: { type: "string" },
      force: { type: "boolean" },
      "hydra-url": { type: "string" },
      "password-file": { type: "string" },
      project: { type: "string" },
      username: { type: "string" },
    },
    strict: true,
  });
  const username = optionalString(values, "username");
  const result = await triggerJobset({
    allowedBranches: splitList(optionalString(values, "allowed-branches"), [
      "main",
      "develop",
    ]),
    branch: optionalString(values, "branch") ?? "develop",
    force: values["force"] === true,
    hydraUrl: requireString(values, "hydra-url"),
    password: readSecretFile(requireString(values, "password-file")),
    project: requireString(values, "project"),
    ...(username !== undefined && { username }),
  });
  console.log(JSON.stringify(result));
};

const runReport = async (arguments_: readonly string[]): Promise<void> => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      context: { type: "string" },
      "dry-run": { type: "boolean" },
      "expected-jobs": { type: "string" },
      "forgejo-url": { type: "string" },
      "hydra-url": { type: "string" },
      jobset: { type: "string" },
      jobsets: { type: "string" },
      limit: { type: "string" },
      project: { type: "string" },
      "public-hydra-url": { type: "string" },
      repo: { type: "string" },
      rev: { type: "string" },
      "token-file": { type: "string" },
    },
    strict: true,
  });
  const jobsetsRaw =
    optionalString(values, "jobsets") ?? optionalString(values, "jobset");

  if (jobsetsRaw === undefined) {
    throw new UsageError("missing required option --jobset or --jobsets");
  }

  const expectedJobsPath = optionalString(values, "expected-jobs");
  const publicHydraUrl = optionalString(values, "public-hydra-url");
  const revision = optionalString(values, "rev");
  const tokenFile = optionalString(values, "token-file");

  const results = await reportStatus({
    context: optionalString(values, "context") ?? "ci/hydra",
    dryRun: values["dry-run"] === true,
    ...(expectedJobsPath !== undefined && { expectedJobsPath }),
    forgejoUrl: requireString(values, "forgejo-url"),
    hydraUrl: requireString(values, "hydra-url"),
    jobsets: splitList(jobsetsRaw, []),
    limit: parseInteger(optionalString(values, "limit"), 3),
    project: requireString(values, "project"),
    ...(publicHydraUrl !== undefined && { publicHydraUrl }),
    repository: requireString(values, "repo"),
    ...(revision !== undefined && { revision }),
    ...(tokenFile !== undefined && { tokenFile }),
  });
  console.log(JSON.stringify(results));
};

const runWait = async (arguments_: readonly string[]): Promise<void> => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      "eval-only": { type: "boolean" },
      "expected-jobs": { type: "string" },
      "hydra-url": { type: "string" },
      jobset: { type: "string" },
      "poll-seconds": { type: "string" },
      project: { type: "string" },
      "public-hydra-url": { type: "string" },
      rev: { type: "string" },
      "timeout-seconds": { type: "string" },
    },
    strict: true,
  });
  const isEvalOnly = values["eval-only"] === true;
  const expectedJobsPath = optionalString(values, "expected-jobs");
  const publicHydraUrl = optionalString(values, "public-hydra-url");
  const pollSeconds = parseInteger(optionalString(values, "poll-seconds"), 10);
  const timeoutSeconds = parseInteger(
    optionalString(values, "timeout-seconds"),
    10_800,
  );
  const result = await waitForRevision({
    evalOnly: isEvalOnly,
    ...(expectedJobsPath !== undefined && { expectedJobsPath }),
    hydraUrl: requireString(values, "hydra-url"),
    jobset: requireString(values, "jobset"),
    onProgress: (message) => {
      console.error(message);
    },
    pollMs: pollSeconds * 1000,
    project: requireString(values, "project"),
    ...(publicHydraUrl !== undefined && { publicHydraUrl }),
    revision: requireString(values, "rev"),
    timeoutMs: timeoutSeconds * 1000,
  });
  console.log(JSON.stringify(result));
  const { decision } = result;
  const isEvalReady =
    decision.eval_id !== null &&
    decision.missing.length === 0 &&
    decision.mismatched.length === 0 &&
    decision.state !== "error";

  if (isEvalOnly) {
    if (!isEvalReady) process.exitCode = 1;
  } else if (decision.state !== "success") {
    process.exitCode = 1;
  }
};

const writeLogBlock = (log: null | string, emptyMessage: string): void => {
  if (log === null || log.trim() === "") {
    console.log(emptyMessage);
    return;
  }

  process.stdout.write(log);
  if (!log.endsWith("\n")) console.log("");
};

const printWatchBody = (result: WatchBuildResult): void => {
  if (result.log !== null) {
    writeLogBlock(result.log, "(build completed with empty log)");
    return;
  }

  if (result.failedSteps.length > 0) {
    for (const step of result.failedSteps) {
      const hostNote = step.machine === null ? "" : ` on ${step.machine}`;
      console.log(`Failed dependency step #${step.stepNumber}${hostNote}:`);
      if (step.drvPath !== null) console.log(`Drv: ${step.drvPath}`);
      console.log(`Log: ${result.target_url}/step/${step.stepNumber}/log`);
      console.log("");
      writeLogBlock(step.log, "(step log unavailable)");
      console.log("");
    }

    return;
  }

  console.log(
    result.buildStatus === 0
      ? "(cached output — no build log)"
      : `(no build log recorded — see ${result.target_url})`,
  );
};

const printWatchOutput = (result: WatchBuildResult): void => {
  const duration =
    result.durationSeconds === null ? "" : ` (${result.durationSeconds}s)`;

  if (!result.streamedLive) {
    console.log(`Hydra build #${result.id}: ${result.job}${duration}`);
    console.log(`URL: ${result.target_url}`);
    if (result.drvPath !== null) console.log(`Drv: ${result.drvPath}`);
    console.log("");
    printWatchBody(result);
  }

  console.log("");
  const icon = result.buildStatus === 0 ? "✔" : "✘";
  console.log(`${icon} ${result.job}: ${result.statusLabel}${duration}`);
};

const runWatchBuild = async (arguments_: readonly string[]): Promise<void> => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      "build-id": { type: "string" },
      "hydra-url": { type: "string" },
      "poll-seconds": { type: "string" },
      "public-hydra-url": { type: "string" },
      "timeout-seconds": { type: "string" },
      "ws-url": { type: "string" },
    },
    strict: true,
  });
  const buildId = parseInteger(requireString(values, "build-id"), 0);
  const publicHydraUrl = optionalString(values, "public-hydra-url");
  const wsUrl = optionalString(values, "ws-url");
  const pollSeconds = parseInteger(optionalString(values, "poll-seconds"), 5);
  const timeoutSeconds = parseInteger(
    optionalString(values, "timeout-seconds"),
    18_000,
  );
  const result = await watchBuild({
    buildId,
    hydraUrl: requireString(values, "hydra-url"),
    onLogLine: (line) => {
      process.stdout.write(`${line}\n`);
    },
    onProgress: (message) => {
      console.error(message);
    },
    onStreamStart: () => {
      console.log(`--- live build log (#${buildId}) ---`);
    },
    pollMs: pollSeconds * 1000,
    ...(publicHydraUrl !== undefined && { publicHydraUrl }),
    timeoutMs: timeoutSeconds * 1000,
    ...(wsUrl !== undefined && { wsUrl }),
  });

  printWatchOutput(result);
  if (result.buildStatus !== 0) process.exitCode = 1;
};

const runInitCache = (arguments_: readonly string[]): void => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      "cache-db": { type: "string" },
    },
    strict: true,
  });
  initEmptyCacheDatabase(
    optionalString(values, "cache-db") ?? "/var/lib/nix-cache/db.sqlite",
  );
};

const runSyncCache = async (arguments_: readonly string[]): Promise<void> => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      "cache-db": { type: "string" },
      "gcroots-dir": { type: "string" },
      "host-db": { type: "string" },
      "hydra-url": { type: "string" },
      jobsets: { type: "string" },
      "keep-nr": { type: "string" },
      project: { type: "string" },
    },
    strict: true,
  });
  const stats = await syncCache({
    cacheDatabasePath:
      optionalString(values, "cache-db") ?? "/var/lib/nix-cache/db.sqlite",
    gcRootsDirectory:
      optionalString(values, "gcroots-dir") ??
      "/nix/var/nix/gcroots/hydra-cache",
    hostDatabasePath:
      optionalString(values, "host-db") ?? "/nix/var/nix/db/db.sqlite",
    hydraUrl: requireString(values, "hydra-url"),
    jobsets: splitList(requireString(values, "jobsets"), []),
    keepNumber: parseInteger(optionalString(values, "keep-nr"), 3),
    project: requireString(values, "project"),
  });
  console.log(JSON.stringify(stats));
};

const runResolveCd = async (arguments_: readonly string[]): Promise<void> => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      "cache-url": { type: "string" },
      "expected-hosts": { type: "string" },
      hosts: { type: "string" },
      "hydra-url": { type: "string" },
      jobsets: { type: "string" },
      out: { type: "string" },
      project: { type: "string" },
      "public-key": { type: "string" },
      "public-key-file": { type: "string" },
      repo: { type: "string" },
      rev: { type: "string" },
    },
    strict: true,
  });
  const keyInline = optionalString(values, "public-key");
  const keyFile = optionalString(values, "public-key-file");
  const trustedPublicKeys: string[] = [];
  if (keyInline !== undefined)
    trustedPublicKeys.push(...splitList(keyInline, []));
  if (keyFile !== undefined) trustedPublicKeys.push(readSecretFile(keyFile));

  if (trustedPublicKeys.length === 0) {
    throw new UsageError(
      "missing required option --public-key or --public-key-file",
    );
  }

  const outputPath = optionalString(values, "out");
  const result = await resolveDeploy({
    cacheUrl: requireString(values, "cache-url"),
    expectedHostsPath: requireString(values, "expected-hosts"),
    hosts: splitList(requireString(values, "hosts"), []),
    hydraUrl: requireString(values, "hydra-url"),
    jobsets: splitList(optionalString(values, "jobsets"), ["main", "develop"]),
    ...(outputPath !== undefined && { outputPath }),
    project: requireString(values, "project"),
    repository: requireString(values, "repo"),
    revision: requireString(values, "rev"),
    trustedPublicKeys,
  });
  console.log(JSON.stringify(result));
};

const USAGE =
  "usage: hydra-bridge <sync-jobsets|trigger|report|wait|watch-build|init-cache|sync-cache|resolve-cd> [options]";

export const main = async (
  argv: readonly string[] = process.argv.slice(2),
): Promise<void> => {
  const [command, ...rest] = argv;

  try {
    switch (command) {
      case "init-cache": {
        runInitCache(rest);
        return;
      }

      case "report": {
        await runReport(rest);
        return;
      }

      case "resolve-cd": {
        await runResolveCd(rest);
        return;
      }

      case "sync-cache": {
        await runSyncCache(rest);
        return;
      }

      case "sync-jobsets": {
        await runSyncJobsets(rest);
        return;
      }

      case "trigger": {
        await runTrigger(rest);
        return;
      }

      case "wait": {
        await runWait(rest);
        return;
      }

      case "watch-build": {
        await runWatchBuild(rest);
        return;
      }

      default: {
        throw new UsageError(USAGE);
      }
    }
  } catch (error) {
    if (
      error instanceof UsageError ||
      (error instanceof Error &&
        "code" in error &&
        String(error.code).startsWith("ERR_PARSE_ARGS"))
    ) {
      console.error(error.message);
      process.exitCode = 2;
      return;
    }

    throw error;
  }
};

if (import.meta.main) {
  await main();
}
