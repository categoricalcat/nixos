export const fail = (prefix: string, error: unknown): void => {
  console.error(
    `${prefix}: ${error instanceof Error ? error.message : String(error)}`,
  );
  process.exitCode = 1;
};

export const usage = (text: string): void => {
  console.error(text);
  process.exitCode = 2;
};
