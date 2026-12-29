import { execFile, type ExecFileOptions } from "node:child_process";

import { errorMessage, fromAsync, Result } from "./outcome.ts";

export const fail = (prefix: string, error: unknown): void => {
  console.error(`${prefix}: ${errorMessage(error)}`);
  process.exitCode = 1;
};

export const usage = (text: string): void => {
  console.error(text);
  process.exitCode = 2;
};

// Keep payloads off argv and never include subprocess diagnostics in tool errors.
export const execFileWithStdin = (
  binary: string,
  arguments_: readonly string[],
  input: Buffer | string,
  options: Pick<
    ExecFileOptions,
    "env" | "killSignal" | "maxBuffer" | "signal" | "timeout"
  >,
  failure: string,
): Promise<string> =>
  new Promise((resolve, reject) => {
    let isPipeFailed = false;

    const child = execFile(
      binary,
      arguments_,
      { ...options, encoding: "utf8" },
      (error, stdout) => {
        if (error || isPipeFailed) reject(new Error(failure));
        else resolve(stdout);
      },
    );

    child.stdin?.on("error", () => {
      isPipeFailed = true;
      child.kill(options.killSignal);
    });
    child.stdin?.end(input);
  });

export const runCli = async (
  prefix: string,
  action: () => Promise<void> | void,
): Promise<void> => {
  const outcome = await fromAsync(action);
  if (Result.isFailure(outcome)) fail(prefix, outcome.failure);
};
