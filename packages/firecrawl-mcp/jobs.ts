import { randomUUID } from "node:crypto";

import { fromPromise, Result, withCleanup } from "../ts-lib/outcome.ts";
import { cacheKey } from "./cache.ts";
import { work } from "./execution.ts";

interface Flight {
  controller: AbortController;
  listeners: Set<() => void>;
  promise: Promise<string>;
  signal: AbortSignal;
  started: boolean;
}
interface Job {
  controller: AbortController;
  expires?: number;
  finishedAt?: number;
  jobId: string;
  payload?: string;
  state: State;
  submittedAt: number;
}

type State = "cancelled" | "failed" | "queued" | "running" | "succeeded";

const jobs = new Map<string, Job>();
const flights = new Map<string, Flight>();
const clients = new Set<AbortController>();
const retention = 300_000;
const isTerminal = (job: Job) => job.expires !== undefined;

function describe(job: Job) {
  return JSON.stringify({
    finishedAt: job.finishedAt,
    jobId: job.jobId,
    retryAfterMs: isTerminal(job) ? 0 : 1000,
    state: job.state,
    submittedAt: job.submittedAt,
  });
}

function finish(
  job: Job,
  state: "cancelled" | "failed" | "succeeded",
  payload: string,
) {
  if (isTerminal(job)) return;
  job.state = state;
  job.payload = payload;
  job.finishedAt = Date.now();
  job.expires = performance.now() + retention;
  setTimeout(() => jobs.delete(job.jobId), retention).unref();
}

const polling = { count: 0, start: 0 };

export function control(arguments_: Record<string, unknown>) {
  const time = performance.now();

  if (time - polling.start >= 1000) {
    polling.start = time;
    polling.count = 0;
  }

  if (++polling.count > 128) throw new Error("poll_limit: retry after 1s");
  const { action, jobId } = arguments_;

  if (typeof jobId !== "string" || !/^[a-f0-9-]{36}$/.test(jobId)) {
    throw new Error("invalid_job_id");
  }

  if (
    typeof action !== "string" ||
    !jobDefinition.inputSchema.properties.action.enum.includes(action)
  ) {
    throw new Error("invalid_job_action");
  }

  const job = jobs.get(jobId);

  if (!job || (job.expires !== undefined && time >= job.expires)) {
    throw new Error("unknown_or_expired_job");
  }

  if (action === "cancel" && !isTerminal(job)) {
    finish(job, "cancelled", "cancelled");
    job.controller.abort();
  } else if (action === "result" && isTerminal(job)) {
    if (job.state !== "succeeded") throw new Error(job.payload);
    return job.payload ?? "";
  }

  return describe(job);
}

export const jobDefinition = {
  description:
    "Same session only. Poll status with jitter, retrieve result when terminal or cancel. Results expire after five minutes.",
  inputSchema: {
    additionalProperties: false,
    properties: {
      action: { enum: ["status", "result", "cancel"], type: "string" },
      jobId: { type: "string" },
    },
    required: ["action", "jobId"],
    type: "object",
  },
  name: "job",
};

export function disconnect() {
  for (const controller of clients) controller.abort();
  jobs.clear();
}

export async function submit(
  name: string,
  arguments_: Record<string, unknown>,
  isDetached: boolean,
  run: () => Promise<string>,
  request?: AbortSignal,
) {
  if (!isDetached && request?.aborted) throw new Error("cancelled");

  if (clients.size >= 128 || (isDetached && jobs.size >= 128)) {
    throw new Error("admission_full: retry later");
  }

  const job: Job = {
    controller: new AbortController(),
    jobId: randomUUID(),
    state: "queued",
    submittedAt: Date.now(),
  };

  const key =
    arguments_["maxAge"] === 0 ? job.jobId : cacheKey(name, arguments_);

  const existing = flights.get(key);

  const flight =
    existing && !existing.signal.aborted ? existing : launch(key, run);

  clients.add(job.controller);

  const pending = waitFor(flight, job, isDetached ? undefined : request);
  if (!isDetached) return pending;
  jobs.set(job.jobId, job);
  void retain(job, pending);
  return describe(job);
}

function launch(key: string, run: () => Promise<string>): Flight {
  const controller = new AbortController();
  const listeners = new Set<() => void>();

  const signal = AbortSignal.any([
    controller.signal,
    AbortSignal.timeout(180_000),
  ]);

  const flight: Flight = {
    controller,
    listeners,
    promise: execute(),
    signal,
    started: false,
  };

  async function execute() {
    // Register the flight and its first listener before starting work.
    await Promise.resolve();

    return await withCleanup(
      async () => {
        signal.throwIfAborted();

        const result = await work.run(
          {
            running() {
              flight.started = true;
              for (const listener of listeners) listener();
            },
            signal,
          },
          run,
        );

        signal.throwIfAborted();
        return result;
      },
      () => {
        if (flights.get(key) === flight) flights.delete(key);
      },
    );
  }

  flights.set(key, flight);
  return flight;
}

async function retain(job: Job, pending: Promise<string>) {
  const outcome = await fromPromise(pending);

  if (Result.isSuccess(outcome)) {
    if (Buffer.byteLength(outcome.success) > 1_048_576) {
      finish(job, "failed", "result_too_large");
    } else {
      finish(job, "succeeded", outcome.success);
    }
  } else {
    finish(
      job,
      "failed",
      outcome.failure instanceof Error
        ? outcome.failure.message.slice(0, 4096)
        : "failed",
    );
  }
}

async function waitFor(flight: Flight, job: Job, request?: AbortSignal) {
  const running = () => {
    if (!isTerminal(job)) job.state = "running";
  };

  if (flight.started) running();
  flight.listeners.add(running);
  const { signal } = job.controller;

  const abortJob = () => {
    job.controller.abort();
  };

  request?.addEventListener("abort", abortJob, { once: true });

  const cancelled = () => {
    flight.listeners.delete(running);
    if (flight.listeners.size === 0) flight.controller.abort();
  };

  signal.addEventListener("abort", cancelled, { once: true });
  let onRejectAbort: (() => void) | undefined;

  return await withCleanup(
    async () => {
      const result = await Promise.race([
        flight.promise,
        new Promise<never>((_, reject) => {
          onRejectAbort = () => reject(new Error("cancelled"));
          signal.addEventListener("abort", onRejectAbort, { once: true });
        }),
      ]);

      signal.throwIfAborted();
      return result;
    },
    () => {
      request?.removeEventListener("abort", abortJob);
      signal.removeEventListener("abort", cancelled);

      if (onRejectAbort !== undefined) {
        signal.removeEventListener("abort", onRejectAbort);
      }

      flight.listeners.delete(running);
      clients.delete(job.controller);
    },
  );
}
