import { mock } from "node:test";

import { withCleanup } from "./outcome.ts";

// mulberry32-style dependency-free PRNG; mixing steps coerce bitwise.
export const mulberry32 = (seed: number): (() => number) => {
  let state = seed;

  return () => {
    state = Math.trunc(state + 0x6d_2b_79_f5);
    let mixed = state;
    mixed = Math.imul(mixed ^ (mixed >>> 15), mixed | 1);
    mixed ^= mixed + Math.imul(mixed ^ (mixed >>> 7), mixed | 61);
    return ((mixed ^ (mixed >>> 14)) >>> 0) / 4_294_967_296;
  };
};

export const shuffle = <T>(items: readonly T[], random: () => number): T[] => {
  const remaining = [...items];
  const picked: T[] = [];

  while (remaining.length > 0) {
    const [item] = remaining.splice(Math.floor(random() * remaining.length), 1);
    if (item !== undefined) picked.push(item);
  }

  return picked;
};

export const captureLogs = async <T>(
  body: () => Promise<T> | T,
): Promise<{ lines: string[]; result: T }> => {
  const lines: string[] = [];

  const log = mock.method(console, "log", (...arguments_: unknown[]) => {
    lines.push(arguments_.map(String).join(" "));
  });

  return await withCleanup(
    async () => ({ lines, result: await body() }),
    () => {
      log.mock.restore();
    },
  );
};
