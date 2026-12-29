// Minimal functional error-handling and resource-cleanup boundary helpers:
// lifts async rejections via Promise.allSettled, provides sync/async cleanup
// combinators, and confines synchronous throwing stdlib calls to a single FFI
// boundary.

export type Result<T, E = unknown> =
  { error: E; ok: false } | { ok: true; value: T };

export const ok = <T>(value: T): { ok: true; value: T } => ({
  ok: true,
  value,
});

export const fail = <E>(error: E): { error: E; ok: false } => ({
  error,
  ok: false,
});

export const fromPromise = async <T>(
  promise: Promise<T>,
): Promise<Result<Awaited<T>, unknown>> => {
  const [settled] = await Promise.allSettled([promise] as const);

  return settled.status === "fulfilled"
    ? ok(settled.value)
    : fail<unknown>(settled.reason);
};

export const fromAsync = async <T>(
  run: () => Promise<T> | T,
): Promise<Result<Awaited<T>, unknown>> => {
  const started = fromThrowable(run);
  if (!started.ok) return started;
  const [settled] = await Promise.allSettled([started.value] as const);

  return settled.status === "fulfilled"
    ? ok(settled.value)
    : fail<unknown>(settled.reason);
};

export const fromThrowable = <T>(run: () => T): Result<T, unknown> => {
  // eslint-disable-next-line no-restricted-syntax -- single synchronous JS FFI boundary
  try {
    return ok(run());
  } catch (error) {
    return fail(error);
  }
};

export const withSyncCleanup = <T>(run: () => T, cleanup: () => void): T => {
  const outcome = fromThrowable(run);
  cleanup();
  if (!outcome.ok) throw outcome.error;
  return outcome.value;
};

export const withCleanup = async <T>(
  run: () => Promise<T>,
  cleanup: () => Promise<void> | void,
): Promise<Awaited<T>> => {
  const outcome = await fromAsync(run);
  await cleanup();
  if (!outcome.ok) throw outcome.error;
  return outcome.value;
};
