import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { isRecord } from "./guards.ts";
import {
  canonicalJson,
  computeRecordPatch,
  fillMissing,
  hasDrift,
  mergePatch,
  mergeUnknown,
  stringifyJson,
} from "./json.ts";
import { mulberry32, shuffle } from "./test-support.ts";

const SAMPLES = 200;

const randomValue = (
  random: () => number,
  depth = 0,
): boolean | null | number | Record<string, unknown> | string | unknown[] => {
  const roll = random();
  if (depth >= 2 || roll < 0.25) return Math.floor(random() * 50);
  if (roll < 0.45) return `v-${Math.floor(random() * 20)}`;
  if (roll < 0.6) return random() < 0.5;
  if (roll < 0.72) return [Math.floor(random() * 10), "x"];
  const record: Record<string, unknown> = {};
  const count = Math.floor(random() * 4);

  for (let index = 0; index < count; index += 1) {
    record[`k${Math.floor(random() * 5)}`] = randomValue(random, depth + 1);
  }

  return record;
};

const randomRecord = (random: () => number): Record<string, unknown> => {
  const value = randomValue(random, 0);
  return isRecord(value) ? value : { k0: value };
};

const reorderRecord = (
  record: Record<string, unknown>,
  random: () => number,
): Record<string, unknown> => {
  const copy: Record<string, unknown> = {};
  const keys = shuffle(Object.keys(record), random);

  for (const key of keys) {
    const entry = record[key];
    copy[key] = isRecord(entry) ? reorderRecord(entry, random) : entry;
  }

  return copy;
};

describe("json merge, canonicalization, and drift helpers", () => {
  it("satisfies mergePatch right-identity, idempotence, frame, and purity across 200 seeded cases", () => {
    const random = mulberry32(77_419);

    for (let index = 0; index < SAMPLES; index += 1) {
      const current = randomRecord(random);
      const desired = randomRecord(random);
      const currentSnapshot = structuredClone(current);
      const desiredSnapshot = structuredClone(desired);

      assert.deepEqual(mergePatch(current, {}), currentSnapshot);

      const once = mergePatch(current, desired);
      const twice = mergePatch(once, desired);
      assert.deepEqual(twice, once);

      const sentinel = `frame-${index}`;
      const withFrame = { ...current, [sentinel]: { nested: index } };
      const framed = mergePatch(withFrame, desired);
      assert.deepEqual(framed[sentinel], { nested: index });

      assert.deepEqual(current, currentSnapshot);
      assert.deepEqual(desired, desiredSnapshot);
    }
  });

  it("canonicalJson is invariant under object key permutation and omits undefined", () => {
    const random = mulberry32(99_301);

    for (let index = 0; index < SAMPLES; index += 1) {
      const record = { ...randomRecord(random), dropped: undefined };
      const permuted = reorderRecord(record, random);
      assert.equal(canonicalJson(record), canonicalJson(permuted));
    }
  });

  it("guards against prototype pollution and handles mergeUnknown, fillMissing, and drift", () => {
    const evil = JSON.parse(
      '{"__proto__":{"polluted":true},"constructor":{"bad":1},"prototype":{"bad":2},"safe":1}',
    ) as Record<string, unknown>;

    const patched = mergePatch({ existing: true }, evil);
    assert.deepEqual(patched, { existing: true, safe: 1 });
    assert.equal(({} as Record<string, unknown>)["polluted"], undefined);

    const jqMerged = mergeUnknown(
      { a: { keep: 1, replace: 2 }, b: [1, 2] },
      { a: { replace: 9 }, b: null, ...evil },
    );

    assert.deepEqual(jqMerged, {
      a: { keep: 1, replace: 9 },
      b: null,
      safe: 1,
    });
    assert.equal(mergeUnknown({ a: 1 }, "override"), "override");

    const target: Record<string, unknown> = {
      a: 1,
      nested: { empty: null, present: false },
    };

    fillMissing(target, {
      a: 99,
      added: "default",
      nested: { empty: "filled", extra: 2, present: true },
    });

    assert.deepEqual(target, {
      a: 1,
      added: "default",
      nested: { empty: "filled", extra: 2, present: false },
    });

    assert.equal(hasDrift({ a: 1 }, { a: 1 }), false);
    assert.equal(hasDrift({ a: 1 }, { a: 2 }), true);
    assert.deepEqual(computeRecordPatch({ a: 1 }, { a: 1, b: 2 }), {
      drifted: true,
      merged: { a: 1, b: 2 },
    });
    assert.equal(stringifyJson({ a: 1 }), '{\n  "a": 1\n}\n');
  });
});
