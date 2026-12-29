// CLI entrypoint for ci-bridge:
// - eval: evaluate flake jobs, pre-substitute upstream hits, pin GC roots, emit matrix JSON
// - build: build one matrix job with cached SSH-banner remote probe & 2-slot local fallback
// - publish: crash-safe Harmonia cache DB + ledger.json + GC root reconciliation
// - init-cache: ensure empty isolated Harmonia SQLite schema exists
// - resolve-cd: verify ledger parity + signed cache closures for zero-build CD

import { parseArgs } from "node:util";

import { readSecretFile } from "../ts-lib/credentials.ts";
import { fromAsync, Result } from "../ts-lib/outcome.ts";
import { parseProbeTargets, runBuild } from "./build.ts";
import { initEmptyCacheDatabase } from "./cache.ts";
import { resolveDeploy } from "./deploy-gate.ts";
import { runEval } from "./eval.ts";
import { runPublish } from "./publish.ts";

class UsageError extends Error {}

const defaults = {
  cacheDb: "/var/lib/nix-cache/db.sqlite",
  gcRootsBase: "/nix/var/nix/gcroots/ci-runs",
  hostDb: "/nix/var/nix/db/db.sqlite",
  ledger: "/var/lib/nix-cache/ledger.json",
  runsDir: "/var/lib/nix-builder/ci-runs",
};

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

const runEvalCommand = async (arguments_: readonly string[]): Promise<void> => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      branch: { type: "string" },
      "eval-lock": { type: "string" },
      event: { type: "string" },
      flake: { type: "string" },
      "gcroots-base": { type: "string" },
      "host-db": { type: "string" },
      "max-memory-size": { type: "string" },
      repo: { type: "string" },
      rev: { type: "string" },
      "run-key": { type: "string" },
      "runs-dir": { type: "string" },
      workers: { type: "string" },
    },
    strict: true,
  });

  const summary = await runEval({
    branch: requireString(values, "branch"),
    evalLockPath:
      optionalString(values, "eval-lock") ?? "/var/lib/nix-builder/eval.lock",
    event: requireString(values, "event"),
    flakeRef: optionalString(values, "flake") ?? ".#hydraJobs",
    gcRootsBaseDirectory:
      optionalString(values, "gcroots-base") ?? defaults.gcRootsBase,
    hostDatabasePath: optionalString(values, "host-db") ?? defaults.hostDb,
    maxMemoryMiB: parseInteger(optionalString(values, "max-memory-size"), 4608),
    repository: requireString(values, "repo"),
    revision: requireString(values, "rev"),
    runKey: requireString(values, "run-key"),
    runsDirectory: optionalString(values, "runs-dir") ?? defaults.runsDir,
    workers: parseInteger(optionalString(values, "workers"), 2),
  });

  console.log(JSON.stringify(summary));
};

const runBuildCommand = async (
  arguments_: readonly string[],
): Promise<void> => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      drv: { type: "string" },
      "gcroots-base": { type: "string" },
      job: { type: "string" },
      "local-slots": { type: "string" },
      "locks-dir": { type: "string" },
      "probe-timeout-ms": { type: "string" },
      "probe-ttl-seconds": { type: "string" },
      "remote-probe": { type: "string" },
      "run-key": { type: "string" },
      "runs-dir": { type: "string" },
    },
    strict: true,
  });

  const drvPath = optionalString(values, "drv");

  const result = await runBuild({
    ...(drvPath !== undefined && { drvPath }),
    gcRootsBaseDirectory:
      optionalString(values, "gcroots-base") ?? defaults.gcRootsBase,
    job: requireString(values, "job"),
    localSlots: parseInteger(optionalString(values, "local-slots"), 2),
    locksDirectory:
      optionalString(values, "locks-dir") ?? "/var/lib/nix-builder/locks",
    probeTimeoutMs: parseInteger(
      optionalString(values, "probe-timeout-ms"),
      2000,
    ),
    probeTtlMs:
      parseInteger(optionalString(values, "probe-ttl-seconds"), 15) * 1000,
    remoteProbes: parseProbeTargets(optionalString(values, "remote-probe")),
    runKey: requireString(values, "run-key"),
    runsDirectory: optionalString(values, "runs-dir") ?? defaults.runsDir,
  });

  const icon = result.status === "ok" ? "✔" : "✘";
  console.log(
    `${icon} ${result.job}: ${result.status} (${result.mode}, ${(result.durationMs / 1000).toFixed(1)}s)`,
  );
  if (result.status !== "ok") process.exitCode = 1;
};

const runPublishCommand = async (
  arguments_: readonly string[],
): Promise<void> => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      "allowed-branches": { type: "string" },
      "cache-db": { type: "string" },
      "gcroots-base": { type: "string" },
      "gcroots-dir": { type: "string" },
      "host-db": { type: "string" },
      "keep-per-branch": { type: "string" },
      ledger: { type: "string" },
      "publish-lock": { type: "string" },
      "run-key": { type: "string" },
      "runs-dir": { type: "string" },
    },
    strict: true,
  });

  const summary = await runPublish({
    allowedBranches: splitList(optionalString(values, "allowed-branches"), [
      "main",
      "develop",
    ]),
    cacheDatabasePath: optionalString(values, "cache-db") ?? defaults.cacheDb,
    gcRootsBaseDirectory:
      optionalString(values, "gcroots-base") ?? defaults.gcRootsBase,
    gcRootsDirectory:
      optionalString(values, "gcroots-dir") ?? "/nix/var/nix/gcroots/nix-cache",
    hostDatabasePath: optionalString(values, "host-db") ?? defaults.hostDb,
    keepPerBranch: parseInteger(optionalString(values, "keep-per-branch"), 3),
    ledgerPath: optionalString(values, "ledger") ?? defaults.ledger,
    lockPath:
      optionalString(values, "publish-lock") ??
      "/var/lib/nix-cache/.publish.lock",
    runKey: requireString(values, "run-key"),
    runsDirectory: optionalString(values, "runs-dir") ?? defaults.runsDir,
  });

  console.log(JSON.stringify(summary));
};

const runInitCacheCommand = (arguments_: readonly string[]): void => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      "cache-db": { type: "string" },
    },
    strict: true,
  });

  initEmptyCacheDatabase(
    optionalString(values, "cache-db") ?? defaults.cacheDb,
  );
};

const runResolveCdCommand = async (
  arguments_: readonly string[],
): Promise<void> => {
  const { values } = parseArgs({
    args: [...arguments_],
    options: {
      "cache-url": { type: "string" },
      "expected-checks": { type: "string" },
      "expected-hosts": { type: "string" },
      hosts: { type: "string" },
      ledger: { type: "string" },
      out: { type: "string" },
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

  if (keyInline !== undefined) {
    trustedPublicKeys.push(...splitList(keyInline, []));
  }

  if (keyFile !== undefined) trustedPublicKeys.push(readSecretFile(keyFile));

  if (trustedPublicKeys.length === 0) {
    throw new UsageError(
      "missing required option --public-key or --public-key-file",
    );
  }

  const expectedChecksPath = optionalString(values, "expected-checks");
  const outputPath = optionalString(values, "out");

  const result = await resolveDeploy({
    cacheUrl: requireString(values, "cache-url"),
    ...(expectedChecksPath !== undefined && { expectedChecksPath }),
    expectedHostsPath: requireString(values, "expected-hosts"),
    hosts: splitList(requireString(values, "hosts"), []),
    ledgerPath: optionalString(values, "ledger") ?? defaults.ledger,
    ...(outputPath !== undefined && { outputPath }),
    repository: requireString(values, "repo"),
    revision: requireString(values, "rev"),
    trustedPublicKeys,
  });

  console.log(JSON.stringify(result));
};

const USAGE =
  "usage: ci-bridge <eval|build|publish|init-cache|resolve-cd> [options]";

export const main = async (
  argv: readonly string[] = process.argv.slice(2),
): Promise<void> => {
  const [command, ...rest] = argv;

  const outcome = await fromAsync(async () => {
    switch (command) {
      case "build": {
        await runBuildCommand(rest);
        return;
      }

      case "eval": {
        await runEvalCommand(rest);
        return;
      }

      case "init-cache": {
        runInitCacheCommand(rest);
        return;
      }

      case "publish": {
        await runPublishCommand(rest);
        return;
      }

      case "resolve-cd": {
        await runResolveCdCommand(rest);
        return;
      }

      default: {
        throw new UsageError(USAGE);
      }
    }
  });

  if (Result.isSuccess(outcome)) return;

  const error = outcome.failure;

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
};

if (import.meta.main) {
  await main();
}
