// Shared types, pure string/record helpers, atomic file writes, and kernel flock leases.

import {
  type ChildProcess,
  spawn,
  type SpawnOptions,
} from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import {
  chmodSync,
  closeSync,
  fsyncSync,
  mkdirSync,
  openSync,
  readFileSync,
  renameSync,
  unlinkSync,
  writeSync,
} from "node:fs";
import path from "node:path";
import { setTimeout as delay } from "node:timers/promises";

import { fromThrowable, withCleanup, withSyncCleanup } from "./outcome.ts";

export type BuildExecutionMode = "local" | "remote" | "remote-fallback-local";

export interface BuildResultRecord {
  drvPath: string;
  durationMs: number;
  exitCode: number;
  finishedAt: string;
  job: string;
  mode: BuildExecutionMode;
  outputs: Record<string, string>;
  status: "failed" | "ok";
}

export interface CacheLedger {
  runs: LedgerRunRecord[];
  version: 1;
}

export interface LedgerJobRecord {
  drvPath: string;
  outputs: Record<string, string>;
  status: LedgerJobStatus;
}

export type LedgerJobStatus = "failed" | "missing" | "ok";

export interface LedgerRunRecord {
  allChecksGreen: boolean;
  branch: string;
  finishedAt: string;
  jobs: Record<string, LedgerJobRecord>;
  repository: string;
  revision: string;
  runId: string;
}

export interface ManifestJob {
  after?: string;
  cached: boolean;
  drvPath: string;
  outputs: Record<string, string>;
}

export interface RunManifest {
  branch: string;
  evaluatedAt: string;
  event: string;
  jobs: Record<string, ManifestJob>;
  repository: string;
  revision: string;
  runKey: string;
  version: 1;
}

export const DEPLOY_JOB_PREFIX = "deploy-";
export const NIXOS_JOB_PREFIX = "nixos-";
export const REVISION_RE = /^[0-9a-f]{40}$/i;
export const RUN_KEY_RE = /^[A-Za-z0-9._-]{1,128}$/;
export const STORE_PREFIX = "/nix/store/";

export const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

export const compareCodeUnit = (left: string, right: string): number => {
  if (left < right) return -1;
  if (left > right) return 1;

  return 0;
};

export const areRecordsEqual = (
  left: Record<string, string>,
  right: Record<string, string>,
): boolean => {
  const leftKeys = Object.keys(left);
  const rightKeys = Object.keys(right);
  return (
    leftKeys.length === rightKeys.length &&
    leftKeys.every((key) => left[key] === right[key])
  );
};

export const trimTrailingSlash = (url: string): string => {
  let end = url.length;
  while (end > 0 && url.codePointAt(end - 1) === 47) end -= 1;
  return url.slice(0, end);
};

export const assertHttpUrl = (url: string): URL => {
  const parsed = new URL(url);

  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
    throw new Error(`unsupported URL scheme: ${url}`);
  }

  return parsed;
};

export const normalizeRepository = (raw: string): string => {
  let cleaned = raw.trim();
  while (cleaned.startsWith("/")) cleaned = cleaned.slice(1);
  while (cleaned.endsWith("/")) cleaned = cleaned.slice(0, -1);
  if (cleaned.endsWith(".git")) cleaned = cleaned.slice(0, -4);
  return cleaned;
};

export const isHostJob = (job: string): boolean =>
  job.startsWith(NIXOS_JOB_PREFIX) || job.startsWith(DEPLOY_JOB_PREFIX);

const isStringRecord = (value: unknown): value is Record<string, string> =>
  isRecord(value) &&
  Object.values(value).every((entry) => typeof entry === "string");

const isManifestJob = (value: unknown): value is ManifestJob =>
  isRecord(value) &&
  typeof value["cached"] === "boolean" &&
  typeof value["drvPath"] === "string" &&
  isStringRecord(value["outputs"]) &&
  (value["after"] === undefined ||
    (typeof value["after"] === "string" && value["after"] !== ""));

const isManifestJobsRecord = (
  value: unknown,
): value is Record<string, ManifestJob> =>
  isRecord(value) &&
  Object.values(value).every((entry) => isManifestJob(entry));

export const loadManifest = (manifestPath: string): RunManifest => {
  const parsed: unknown = JSON.parse(readFileSync(manifestPath, "utf8"));

  if (
    !isRecord(parsed) ||
    parsed["version"] !== 1 ||
    typeof parsed["branch"] !== "string" ||
    typeof parsed["evaluatedAt"] !== "string" ||
    typeof parsed["event"] !== "string" ||
    typeof parsed["repository"] !== "string" ||
    typeof parsed["revision"] !== "string" ||
    typeof parsed["runKey"] !== "string" ||
    !isManifestJobsRecord(parsed["jobs"])
  ) {
    throw new Error(`invalid run manifest: ${manifestPath}`);
  }

  return {
    branch: parsed["branch"],
    evaluatedAt: parsed["evaluatedAt"],
    event: parsed["event"],
    jobs: parsed["jobs"],
    repository: parsed["repository"],
    revision: parsed["revision"],
    runKey: parsed["runKey"],
    version: 1,
  };
};

export const assertRunKey = (runKey: string): string => {
  if (runKey === "." || runKey === ".." || !RUN_KEY_RE.test(runKey)) {
    throw new Error(`invalid run key: ${runKey}`);
  }

  return runKey;
};

export const safeJobToken = (job: string): string => {
  const prefix = job.replaceAll(/[^A-Za-z0-9_-]/g, "_").slice(0, 80) || "job";
  const hash = createHash("sha256").update(job).digest("hex").slice(0, 8);
  return `${prefix}-${hash}`;
};

// Single-line credential/key files: strip at most one trailing line ending.
export const readSecretFile = (filePath: string): string => {
  let secret = readFileSync(filePath, "utf8");
  if (secret.endsWith("\n")) secret = secret.slice(0, -1);
  if (secret.endsWith("\r")) secret = secret.slice(0, -1);

  if (secret === "" || secret.includes("\n") || secret.includes("\r")) {
    throw new Error(`invalid secret file: ${filePath}`);
  }

  return secret;
};

export const writeFileAtomic = (
  filePath: string,
  contents: string,
  mode = 0o644,
): void => {
  const directory = path.dirname(filePath);
  mkdirSync(directory, { recursive: true });
  const suffix = randomBytes(6).toString("hex");

  const temporaryPath = path.join(
    directory,
    `.${path.basename(filePath)}.tmp.${suffix}`,
  );

  const commitOutcome = fromThrowable(() => {
    const descriptor = openSync(temporaryPath, "wx", mode);

    withSyncCleanup(
      () => {
        writeSync(descriptor, contents, undefined, "utf8");
        fsyncSync(descriptor);
      },
      () => {
        closeSync(descriptor);
      },
    );

    chmodSync(temporaryPath, mode);
    renameSync(temporaryPath, filePath);
  });

  if (commitOutcome.ok) {
    return;
  }

  // Best-effort cleanup of failed temp file.
  fromThrowable(() => {
    unlinkSync(temporaryPath);
  });
  throw commitOutcome.error;
};

export const spawnCommand = (
  command: string,
  arguments_: readonly string[],
  options: SpawnOptions,
): ChildProcess => spawn(command, arguments_, options);

interface FlockLease {
  release: () => Promise<void>;
}

const acquireFlockLease = (
  lockPath: string,
  isNonBlocking: boolean,
): Promise<FlockLease | null> => {
  mkdirSync(path.dirname(lockPath), { recursive: true });

  return new Promise((resolve, reject) => {
    const arguments_ = [
      ...(isNonBlocking ? ["-n"] : []),
      "-x",
      lockPath,
      "/bin/sh",
      "-c",
      "printf A; read _ || true",
    ];

    const child = spawnCommand("flock", arguments_, {
      stdio: ["pipe", "pipe", "pipe"],
    });

    let isAcquired = false;
    let stderr = "";

    const release = (): Promise<void> =>
      new Promise((done) => {
        if (child.exitCode !== null || child.signalCode !== null) {
          done();
          return;
        }

        child.once("close", () => {
          done();
        });
        child.stdin?.end();
      });

    child.stdout?.on("data", (chunk: Buffer) => {
      if (isAcquired || !chunk.toString("utf8").includes("A")) {
        return;
      }

      isAcquired = true;
      resolve({ release });
    });

    child.stderr?.on("data", (chunk: Buffer) => {
      stderr += chunk.toString("utf8");
    });

    child.once("error", (error) => {
      if (!isAcquired) reject(error);
    });

    child.once("close", (code) => {
      if (isAcquired) return;

      if (isNonBlocking && code === 1 && stderr.trim() === "") {
        resolve(null);
        return;
      }

      reject(
        new Error(
          `flock ${lockPath} failed (exit ${String(code)}): ${stderr.trim()}`,
        ),
      );
    });
  });
};

export const withFileLock = async <T>(
  lockPath: string,
  action: () => Promise<T> | T,
): Promise<T> => {
  const lease = await acquireFlockLease(lockPath, false);

  if (lease === null) {
    throw new Error(`unable to acquire lock: ${lockPath}`);
  }

  return withCleanup(action, lease.release);
};

export const withSlotLock = async <T>(
  slotsDirectory: string,
  slotCount: number,
  action: (slotIndex: number) => Promise<T> | T,
  pollMs = 200,
): Promise<T> => {
  if (!Number.isSafeInteger(slotCount) || slotCount < 1) {
    throw new Error(`invalid slot count: ${String(slotCount)}`);
  }

  mkdirSync(slotsDirectory, { recursive: true });

  while (true) {
    for (let index = 0; index < slotCount; index += 1) {
      const slotPath = path.join(slotsDirectory, `local-slot-${index}.lock`);
      const lease = await acquireFlockLease(slotPath, true);

      if (lease !== null) {
        return withCleanup(() => action(index), lease.release);
      }
    }

    await delay(pollMs);
  }
};
