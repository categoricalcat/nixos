// Discriminated-union Result (Either E T) and boundary combinators that lift
// throwing JS/Node APIs and Promise rejections into explicit values, keeping
// application logic free of try/catch blocks.

export type Result<T, E = unknown> =
  { error: E; ok: false } | { ok: true; value: T };

export const ok = <T>(value: T): Result<T, never> => ({ ok: true, value });

export const fail = <E>(error: E): Result<never, E> => ({ error, ok: false });

export const map = <T, U, E>(
  result: Result<T, E>,
  transform: (value: T) => U,
): Result<U, E> => (result.ok ? ok(transform(result.value)) : result);

export const flatMap = <T, U, E>(
  result: Result<T, E>,
  transform: (value: T) => Result<U, E>,
): Result<U, E> => (result.ok ? transform(result.value) : result);

// Async boundary: Promise.allSettled never rejects, lifting any fulfillment
// or rejection into Result without try/catch.
export async function fromPromise<T>(
  promise: Promise<T>,
): Promise<Result<Awaited<T>, unknown>> {
  const [settled] = await Promise.allSettled([promise] as const);

  return settled.status === "fulfilled"
    ? ok(settled.value)
    : fail<unknown>(settled.reason);
}

// Lifts both synchronous throws and async rejections from a thunk into Result.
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

// Single synchronous JS FFI boundary for throwing stdlib APIs (JSON.parse,
// decodeURIComponent) and throwing validators.
export function fromThrowable<T>(run: () => T): Result<T, unknown> {
  // eslint-disable-next-line no-restricted-syntax -- single synchronous JS FFI boundary
  try {
    return ok(run());
  } catch (error) {
    return fail(error);
  }
}

// Runs cleanup unconditionally after run settles, preserving run's value or
// rejection (unless cleanup itself rejects).
export async function withCleanup<T>(
  run: () => Promise<T>,
  cleanup: () => Promise<void> | void,
): Promise<Awaited<T>> {
  const outcome = await fromAsync(run);
  await cleanup();

  if (!outcome.ok) throw outcome.error;

  return outcome.value;
}

export const parseJson = (raw: string): Result<unknown, unknown> =>
  fromThrowable(() => JSON.parse(raw) as unknown);
