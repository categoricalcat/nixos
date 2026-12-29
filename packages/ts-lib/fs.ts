// Crash-safe atomic file writes, optional ENOENT reads, and bounded byte
// stream readers without imperative try/catch blocks.

import { randomBytes } from "node:crypto";
import {
  chmodSync,
  closeSync,
  fchmodSync,
  fsyncSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

import { hasErrorCode } from "./guards.ts";
import { Result, withSyncCleanup } from "./outcome.ts";

export interface AtomicWriteOptions {
  readonly dirMode?: number;
  readonly fsync?: boolean;
  readonly mode?: number;
}

export const writeFileAtomic = (
  filePath: string,
  contents: string,
  options: AtomicWriteOptions = {},
): void => {
  const { dirMode, fsync = true, mode = 0o644 } = options;
  const directory = path.dirname(filePath);

  if (dirMode === undefined) {
    mkdirSync(directory, { recursive: true });
  } else {
    mkdirSync(directory, { mode: dirMode, recursive: true });
    chmodSync(directory, dirMode);
  }

  const suffix = randomBytes(6).toString("hex");

  const temporaryPath = path.join(
    directory,
    `.${path.basename(filePath)}.tmp.${suffix}`,
  );

  // Only clean up a temporary file that this writer created.
  const descriptor = openSync(temporaryPath, "wx", mode);

  const committed = Result.try(() => {
    withSyncCleanup(
      () => {
        writeFileSync(descriptor, contents, "utf8");
        fchmodSync(descriptor, mode);
        if (fsync) fsyncSync(descriptor);
      },
      () => {
        closeSync(descriptor);
      },
    );

    renameSync(temporaryPath, filePath);
  });

  if (Result.isSuccess(committed)) return;

  Result.try(() => {
    rmSync(temporaryPath, { force: true });
  });
  throw committed.failure;
};

export const readTextIfExists = (
  filePath: string,
  options: { readonly eaccesHint?: string } = {},
): string | undefined => {
  const read = Result.try(() => readFileSync(filePath, "utf8"));
  if (Result.isSuccess(read)) return read.success;
  if (hasErrorCode(read.failure, "ENOENT")) return undefined;

  if (
    options.eaccesHint !== undefined &&
    hasErrorCode(read.failure, "EACCES")
  ) {
    throw new Error(`cannot read ${filePath}${options.eaccesHint}`, {
      cause: read.failure,
    });
  }

  throw read.failure;
};

export const readStreamBytes = async (
  stream: AsyncIterable<Buffer | string | Uint8Array>,
  limit: number,
  errorCode = "input_limit",
): Promise<Buffer> => {
  const chunks: Buffer[] = [];
  let size = 0;

  for await (const chunk of stream) {
    const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    size += buffer.length;
    if (size > limit) throw new Error(errorCode);
    chunks.push(buffer);
  }

  return Buffer.concat(chunks, size);
};

export const withWorkdir = <T>(
  prefix: string,
  run: (directory: string) => T,
): T => {
  const directory = mkdtempSync(path.join(tmpdir(), prefix));

  return withSyncCleanup(
    () => run(directory),
    () => {
      rmSync(directory, { force: true, recursive: true });
    },
  );
};
