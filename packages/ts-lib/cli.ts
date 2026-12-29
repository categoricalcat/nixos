import { errorMessage, fromAsync, Result } from "./outcome.ts";

export const fail = (prefix: string, error: unknown): void => {
  console.error(`${prefix}: ${errorMessage(error)}`);
  process.exitCode = 1;
};

export const usage = (text: string): void => {
  console.error(text);
  process.exitCode = 2;
};

export const runCli = async (
  prefix: string,
  action: () => Promise<void> | void,
): Promise<void> => {
  const outcome = await fromAsync(action);
  if (Result.isFailure(outcome)) fail(prefix, outcome.failure);
};
