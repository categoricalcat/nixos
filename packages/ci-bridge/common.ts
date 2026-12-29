// Shared types, manifest and ledger schemas, and kernel flock leases.

import {
  type ChildProcess,
  spawn,
  type SpawnOptions,
} from "node:child_process";
import { createHash } from "node:crypto";
import { mkdirSync } from "node:fs";
import path from "node:path";
import { setTimeout as delay } from "node:timers/promises";

import { withCleanup } from "../ts-lib/outcome.ts";
import {
  decodeJsonFile,
  NonEmptyString,
  Schema,
  StringRecord,
} from "../ts-lib/schema.ts";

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

const jobFields = { drvPath: Schema.String, outputs: StringRecord };

const runFields = {
  branch: Schema.String,
  repository: Schema.String,
  revision: Schema.String,
};

const LedgerJob = Schema.Struct({
  ...jobFields,
  status: Schema.Literals(["failed", "missing", "ok"]),
});

const LedgerRun = Schema.Struct({
  ...runFields,
  allChecksGreen: Schema.Boolean,
  finishedAt: Schema.String,
  jobs: Schema.Record(Schema.String, LedgerJob),
  runId: Schema.String,
});

export const CacheLedger = Schema.Struct({
  runs: Schema.Array(LedgerRun),
  version: Schema.Literal(1),
});

export type CacheLedger = typeof CacheLedger.Type;
export type LedgerJobRecord = typeof LedgerJob.Type;
export type LedgerJobStatus = LedgerJobRecord["status"];
export type LedgerRunRecord = typeof LedgerRun.Type;

const Job = Schema.Struct({
  ...jobFields,
  after: Schema.optionalKey(NonEmptyString),
  cached: Schema.Boolean,
});

const Manifest = Schema.Struct({
  ...runFields,
  evaluatedAt: Schema.String,
  event: Schema.String,
  jobs: Schema.Record(Schema.String, Job),
  runKey: Schema.String,
  version: Schema.Literal(1),
});

export type ManifestJob = typeof Job.Type;
export type RunManifest = typeof Manifest.Type;

export const DEPLOY_JOB_PREFIX = "deploy-";
export const NIXOS_JOB_PREFIX = "nixos-";
export const REVISION_RE = /^[0-9a-f]{40}$/i;
export const RUN_KEY_RE = /^[A-Za-z0-9._-]{1,128}$/;
export const STORE_PREFIX = "/nix/store/";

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

export const loadManifest = (manifestPath: string): RunManifest =>
  decodeJsonFile(
    Manifest,
    manifestPath,
    `invalid run manifest: ${manifestPath}`,
  );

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

export const commandExitCode = (
  code: null | number,
  signal: NodeJS.Signals | null,
): number => code ?? (signal === null ? 1 : 128);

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
