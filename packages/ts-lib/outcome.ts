// Boundary adapters bridging Promise rejections, throwing JS FFI calls,
// JSON parsing, and cleanup callbacks to Effect Result without try/catch.

import * as Result from "effect/Result";

export const errorMessage = (error: unknown): string =>
  error instanceof Error ? error.message : String(error);

export const fromThrowable = Result.try;

export const fromPromise = async <T>(
  promise: Promise<T>,
): Promise<Result.Result<Awaited<T>, unknown>> => {
  const [settled] = await Promise.allSettled([promise] as const);

  return settled.status === "fulfilled"
    ? Result.succeed(settled.value)
    : Result.fail<unknown>(settled.reason);
};

export const fromAsync = async <T>(
  run: () => Promise<T> | T,
): Promise<Result.Result<Awaited<T>, unknown>> => {
  const started = Result.try(run);
  if (Result.isFailure(started)) return Result.fail<unknown>(started.failure);
  const [settled] = await Promise.allSettled([started.success] as const);

  return settled.status === "fulfilled"
    ? Result.succeed(settled.value)
    : Result.fail<unknown>(settled.reason);
};

export const withSyncCleanup = <T>(run: () => T, cleanup: () => void): T => {
  const outcome = Result.try(run);
  cleanup();
  if (Result.isFailure(outcome)) throw outcome.failure;
  return outcome.success;
};

export const withCleanup = async <T>(
  run: () => Promise<T> | T,
  cleanup: () => Promise<void> | void,
): Promise<Awaited<T>> => {
  const outcome = await fromAsync(run);
  await cleanup();
  if (Result.isFailure(outcome)) throw outcome.failure;
  return outcome.success;
};

export const parseJson = (raw: string): Result.Result<unknown, unknown> =>
  Result.try(() => JSON.parse(raw) as unknown);

export { flow, pipe } from "effect/Function";
export * as Result from "effect/Result";
