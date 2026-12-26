// Matrix job builder with cached SSH-banner remote probe, single local fallback
// retry on SSH transport drops, bounded 2-slot local flock concurrency, and
// self-contained `nix log` printing on shared-dependency failures.

import { existsSync, mkdirSync, readFileSync } from "node:fs";
import net from "node:net";
import path from "node:path";

import {
  assertRunKey,
  type BuildExecutionMode,
  type BuildResultRecord,
  isRecord,
  type RunManifest,
  safeJobToken,
  spawnCommand,
  withFileLock,
  withSlotLock,
  writeFileAtomic,
} from "./common.ts";

export interface BuildOptions {
  drvPath?: string;
  gcRootsBaseDirectory: string;
  job: string;
  localSlots: number;
  locksDirectory: string;
  probeTimeoutMs: number;
  probeTtlMs: number;
  remoteProbes: readonly ProbeTarget[];
  runKey: string;
  runsDirectory: string;
}

export interface ProbeTarget {
  host: string;
  port: number;
}

interface ProbeCacheRecord {
  checkedAt: number;
  online: boolean;
  targetsKey: string;
}

const MAX_STDERR_BYTES = 256 * 1024;
const MAX_FAILED_LOGS = 5;

const TRANSPORT_FAILURE_PATTERNS = [
  /cannot connect to host/i,
  /connection timed out/i,
  /connection refused/i,
  /connection closed by/i,
  /connection reset by peer/i,
  /broken pipe/i,
  /unexpected end-of-file/i,
  /failed to start build hook/i,
  /unable to start any build/i,
  /ssh(?:\s+process)?\s+exited/i,
  /kex_exchange_identification/i,
  /no route to host/i,
  /host is down/i,
  /network is unreachable/i,
];

export const parseProbeTargets = (raw: string | undefined): ProbeTarget[] => {
  if (raw === undefined || raw.trim() === "") return [];

  const targets: ProbeTarget[] = [];
  const entries = raw
    .split(",")
    .map((part) => part.trim())
    .filter((part) => part !== "");

  for (const entry of entries) {
    let host: string;
    let portText: string;

    if (entry.startsWith("[")) {
      const closing = entry.indexOf("]:");
      if (closing === -1) throw new Error(`invalid probe target: ${entry}`);
      host = entry.slice(1, closing);
      portText = entry.slice(closing + 2);
    } else {
      const colon = entry.lastIndexOf(":");
      if (colon === -1) throw new Error(`invalid probe target: ${entry}`);
      host = entry.slice(0, colon);
      portText = entry.slice(colon + 1);
    }

    const port = Number(portText);

    if (
      host === "" ||
      !Number.isSafeInteger(port) ||
      port < 1 ||
      port > 65_535
    ) {
      throw new Error(`invalid probe target: ${entry}`);
    }

    targets.push({ host, port });
  }

  return targets;
};

export const isRemoteTransportFailure = (stderr: string): boolean => {
  const isDerivationFailure =
    /builder for '\/nix\/store\/[^']+\.drv' failed/i.test(stderr) ||
    /Reason: builder failed with exit code/i.test(stderr);
  return (
    !isDerivationFailure &&
    TRANSPORT_FAILURE_PATTERNS.some((pattern) => pattern.test(stderr))
  );
};

export const extractFailedDerivations = (
  stderr: string,
  fallbackDrvPath: string,
): string[] => {
  const found: string[] = [];
  const seen = new Set<string>();

  const add = (candidate: string | undefined): void => {
    if (candidate === undefined || candidate === "" || seen.has(candidate)) {
      return;
    }

    seen.add(candidate);
    found.push(candidate);
  };

  const priorityPatterns = [
    /nix log\s+(\/nix\/store\/[0-9a-z]{32}-[^\s'"]+\.drv)/g,
    /Cannot build '(\/nix\/store\/[0-9a-z]{32}-[^']+\.drv)'/g,
    /builder for '(\/nix\/store\/[0-9a-z]{32}-[^']+\.drv)' failed/g,
  ];

  for (const pattern of priorityPatterns) {
    for (const match of stderr.matchAll(pattern)) {
      add(match[1]);
    }
  }

  if (found.length === 0 && fallbackDrvPath.endsWith(".drv")) {
    add(fallbackDrvPath);
  }

  return found.slice(0, MAX_FAILED_LOGS);
};

export const isSshBannerReachable = (
  target: ProbeTarget,
  timeoutMs = 2000,
): Promise<boolean> =>
  new Promise((resolve) => {
    let isSettled = false;
    let received = "";
    const socket = net.createConnection({
      host: target.host,
      port: target.port,
    });

    const finish = (isOnline: boolean): void => {
      if (isSettled) return;
      isSettled = true;
      socket.destroy();
      resolve(isOnline);
    };

    socket.setTimeout(timeoutMs);
    socket.on("data", (chunk: Buffer) => {
      received += chunk.toString("latin1");

      if (received.startsWith("SSH-")) {
        finish(true);
      } else if (received.length >= 4) {
        finish(false);
      }
    });
    socket.on("timeout", () => {
      finish(false);
    });
    socket.on("error", () => {
      finish(false);
    });
    socket.on("close", () => {
      finish(false);
    });
  });

const readProbeCache = (cachePath: string): null | ProbeCacheRecord => {
  if (!existsSync(cachePath)) return null;

  try {
    const parsed: unknown = JSON.parse(readFileSync(cachePath, "utf8"));

    if (
      isRecord(parsed) &&
      typeof parsed["checkedAt"] === "number" &&
      typeof parsed["online"] === "boolean" &&
      typeof parsed["targetsKey"] === "string"
    ) {
      return {
        checkedAt: parsed["checkedAt"],
        online: parsed["online"],
        targetsKey: parsed["targetsKey"],
      };
    }
  } catch {
    // Ignore corrupt cache and re-probe.
  }

  return null;
};

export const isAnyRemoteBuilderOnline = async (
  targets: readonly ProbeTarget[],
  locksDirectory: string,
  timeoutMs = 2000,
  ttlMs = 15_000,
  shouldForceRefresh = false,
): Promise<boolean> => {
  if (targets.length === 0) return false;

  const targetsKey = targets
    .map((target) => `${target.host}:${target.port}`)
    .join(",");
  const cachePath = path.join(locksDirectory, "remote-probe-cache.json");
  const lockPath = path.join(locksDirectory, "remote-probe.lock");

  return withFileLock(lockPath, async () => {
    const now = Date.now();

    if (!shouldForceRefresh && ttlMs > 0) {
      const cached = readProbeCache(cachePath);

      if (
        cached !== null &&
        cached.targetsKey === targetsKey &&
        now - cached.checkedAt < ttlMs
      ) {
        return cached.online;
      }
    }

    let isOnline = false;

    for (const target of targets) {
      if (await isSshBannerReachable(target, timeoutMs)) {
        isOnline = true;
        break;
      }
    }

    writeFileAtomic(
      cachePath,
      `${JSON.stringify({ checkedAt: Date.now(), online: isOnline, targetsKey })}\n`,
      0o644,
    );
    return isOnline;
  });
};

const runNixBuildStreaming = (
  arguments_: readonly string[],
): Promise<{ exitCode: number; stderrTail: string }> =>
  new Promise((resolve, reject) => {
    const child = spawnCommand("nix", arguments_, {
      stdio: ["ignore", "pipe", "pipe"],
    });
    let stderrTail = "";

    child.stdout?.on("data", (chunk: Buffer) => {
      process.stdout.write(chunk);
    });

    child.stderr?.on("data", (chunk: Buffer) => {
      process.stderr.write(chunk);
      stderrTail += chunk.toString("utf8");

      if (stderrTail.length > MAX_STDERR_BYTES) {
        stderrTail = stderrTail.slice(-MAX_STDERR_BYTES);
      }
    });

    child.once("error", reject);
    child.once("close", (code, signal) => {
      resolve({
        exitCode: code ?? (signal === null ? 1 : 128),
        stderrTail,
      });
    });
  });

const printFailedDerivationLogs = async (
  stderrTail: string,
  fallbackDrvPath: string,
): Promise<void> => {
  const drvs = extractFailedDerivations(stderrTail, fallbackDrvPath);

  for (const drv of drvs) {
    await new Promise<void>((resolve) => {
      const child = spawnCommand(
        "nix",
        ["--extra-experimental-features", "nix-command", "log", drv],
        { stdio: ["ignore", "pipe", "ignore"] },
      );
      let isHeaderPrinted = false;

      child.stdout?.on("data", (chunk: Buffer) => {
        if (!isHeaderPrinted) {
          isHeaderPrinted = true;
          console.log(`\n--- nix log ${drv} ---`);
        }

        process.stdout.write(chunk);
      });
      child.once("error", () => {
        resolve();
      });
      child.once("close", () => {
        if (isHeaderPrinted) console.log(`--- end nix log ${drv} ---`);
        resolve();
      });
    });
  }
};

const loadManifest = (manifestPath: string): RunManifest => {
  const parsed: unknown = JSON.parse(readFileSync(manifestPath, "utf8"));

  if (
    !isRecord(parsed) ||
    parsed["version"] !== 1 ||
    !isRecord(parsed["jobs"])
  ) {
    throw new Error(`invalid run manifest: ${manifestPath}`);
  }

  return parsed as unknown as RunManifest;
};

export const resolveBuildSpec = (
  manifest: RunManifest,
  runKey: string,
  job: string,
  explicitDrvPath?: string,
): { drvPath: string; outputs: Record<string, string> } => {
  const spec = manifest.jobs[job];

  if (spec === undefined) {
    throw new Error(`job '${job}' not found in manifest for run '${runKey}'`);
  }

  if (explicitDrvPath !== undefined && spec.drvPath !== explicitDrvPath) {
    throw new Error(
      `drvPath mismatch for '${job}' (manifest ${spec.drvPath} != arg ${explicitDrvPath})`,
    );
  }

  return { drvPath: spec.drvPath, outputs: spec.outputs };
};

export const runBuild = async (
  options: BuildOptions,
): Promise<BuildResultRecord> => {
  const runKey = assertRunKey(options.runKey);
  const runDirectory = path.join(options.runsDirectory, runKey);
  const manifest = loadManifest(path.join(runDirectory, "manifest.json"));
  const { drvPath, outputs } = resolveBuildSpec(
    manifest,
    runKey,
    options.job,
    options.drvPath,
  );

  const runGcRootsDirectory = path.join(options.gcRootsBaseDirectory, runKey);
  mkdirSync(runGcRootsDirectory, { recursive: true });
  const jobToken = safeJobToken(options.job);
  const outLink = path.join(runGcRootsDirectory, `out-${jobToken}`);
  const installable = `${drvPath}^*`;
  const baseArguments = [
    "--extra-experimental-features",
    "nix-command flakes",
    "build",
    "-L",
    "--out-link",
    outLink,
  ];
  const localBuildArguments = [
    ...baseArguments,
    "--option",
    "builders",
    "",
    "--option",
    "max-jobs",
    "1",
    "--",
    installable,
  ];

  const startedAt = Date.now();
  const isRemoteOnline = await isAnyRemoteBuilderOnline(
    options.remoteProbes,
    options.locksDirectory,
    options.probeTimeoutMs,
    options.probeTtlMs,
    false,
  );

  let mode: BuildExecutionMode;
  let exitCode: number;
  let stderrTail: string;

  if (isRemoteOnline) {
    mode = "remote";
    const remoteResult = await runNixBuildStreaming([
      ...baseArguments,
      "--",
      installable,
    ]);
    exitCode = remoteResult.exitCode;
    stderrTail = remoteResult.stderrTail;

    if (exitCode !== 0) {
      const isTransport = isRemoteTransportFailure(stderrTail);
      const isStillOnline = isTransport
        ? false
        : await isAnyRemoteBuilderOnline(
            options.remoteProbes,
            options.locksDirectory,
            options.probeTimeoutMs,
            options.probeTtlMs,
            true,
          );

      if (isTransport || !isStillOnline) {
        console.error(
          `ci-bridge build: remote builder drop detected for ${options.job}; retrying once locally`,
        );
        mode = "remote-fallback-local";
        const fallbackResult = await withSlotLock(
          options.locksDirectory,
          options.localSlots,
          () => runNixBuildStreaming(localBuildArguments),
        );
        exitCode = fallbackResult.exitCode;
        stderrTail = fallbackResult.stderrTail;
      }
    }
  } else {
    mode = "local";
    const localResult = await withSlotLock(
      options.locksDirectory,
      options.localSlots,
      () => runNixBuildStreaming(localBuildArguments),
    );
    exitCode = localResult.exitCode;
    stderrTail = localResult.stderrTail;
  }

  if (exitCode !== 0) {
    await printFailedDerivationLogs(stderrTail, drvPath);
  }

  const record: BuildResultRecord = {
    drvPath,
    durationMs: Date.now() - startedAt,
    exitCode,
    finishedAt: new Date().toISOString(),
    job: options.job,
    mode,
    outputs,
    status: exitCode === 0 ? "ok" : "failed",
  };
  const resultPath = path.join(runDirectory, "results", `${jobToken}.json`);
  writeFileAtomic(resultPath, `${JSON.stringify(record, null, 2)}\n`, 0o644);

  return record;
};
