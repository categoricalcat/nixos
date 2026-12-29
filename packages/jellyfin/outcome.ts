// Explicit Result values and boundary adapters for throwing JS/Promise APIs.

export type Result<T, Failure = unknown> =
  { error: Failure; ok: false } | { ok: true; value: T };

export const ok = <T>(value: T): { ok: true; value: T } => ({
  ok: true,
  value,
});

export const fail = <Failure>(
  error: Failure,
): { error: Failure; ok: false } => ({
  error,
  ok: false,
});

export const errorMessage = (error: unknown): string =>
  error instanceof Error ? error.message : String(error);

export const fromPromise = async <T>(
  promise: Promise<T>,
): Promise<Result<Awaited<T>>> => {
  const [settled] = await Promise.allSettled([promise] as const);

  return settled.status === "fulfilled"
    ? ok(settled.value)
    : fail<unknown>(settled.reason);
};

export const fromAsync = async <T>(
  run: () => Promise<T> | T,
): Promise<Result<Awaited<T>>> => {
  const started = fromThrowable(run);
  if (!started.ok) return started;
  const [settled] = await Promise.allSettled([started.value] as const);

  return settled.status === "fulfilled"
    ? ok(settled.value)
    : fail<unknown>(settled.reason);
};

export const fromThrowable = <T>(run: () => T): Result<T> => {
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
  run: () => Promise<T> | T,
  cleanup: () => Promise<void> | void,
): Promise<Awaited<T>> => {
  const outcome = await fromAsync(run);
  await cleanup();
  if (!outcome.ok) throw outcome.error;
  return outcome.value;
};
