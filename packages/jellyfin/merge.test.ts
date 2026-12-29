import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";

import { readSecretFile } from "../ts-lib/credentials.ts";
import { isRecord } from "../ts-lib/guards.ts";
import { hasDrift, mergePatch } from "../ts-lib/json.ts";
import { withSyncCleanup } from "../ts-lib/outcome.ts";
import { diffMediaPaths, isSameGuidSet, normalizeMediaPath } from "./merge.ts";

// Deterministic PRNG (Mulberry32) so property tests are 100% reproducible.
const createPrng = (seed: number): (() => number) => {
  let state = seed >>> 0;

  return (): number => {
    state = (state + 0x6d_2b_79_f5) >>> 0;
    let mixed = Math.imul(state ^ (state >>> 15), 1 | state);
    mixed ^= mixed + Math.imul(mixed ^ (mixed >>> 7), 61 | mixed);
    return ((mixed ^ (mixed >>> 14)) >>> 0) / 4_294_967_296;
  };
};

const KEYS = ["a", "b", "c", "d", "e", "f"] as const;

const randomInt = (next: () => number, maxExclusive: number): number =>
  Math.floor(next() * maxExclusive);

const randomScalar = (next: () => number): unknown => {
  const kind = randomInt(next, 5);
  if (kind === 0) return randomInt(next, 50);
  if (kind === 1) return next() < 0.5;
  if (kind === 2) return `s${String(randomInt(next, 10))}`;
  if (kind === 3) return null;
  return Array.from(
    { length: randomInt(next, 4) },
    () => `x${String(randomInt(next, 5))}`,
  );
};

const randomRecord = (
  next: () => number,
  maxDepth = 2,
): Record<string, unknown> => {
  const out: Record<string, unknown> = {};

  for (const key of KEYS) {
    if (next() < 0.45) continue;
    out[key] =
      maxDepth > 0 && next() < 0.4
        ? randomRecord(next, maxDepth - 1)
        : randomScalar(next);
  }

  return out;
};

// Fixed-schema generator where keys a,b are always records and c..f are scalars
// so schema-compatible patch associativity can be checked directly.
const randomTypedRecord = (next: () => number): Record<string, unknown> => {
  const out: Record<string, unknown> = {};

  for (const key of ["a", "b"]) {
    if (next() < 0.5) continue;
    const nested: Record<string, unknown> = {};

    for (const sub of ["x", "y", "z"]) {
      if (next() < 0.5) continue;
      nested[sub] = randomScalar(next);
    }

    out[key] = nested;
  }

  for (const key of ["c", "d", "e", "f"]) {
    if (next() < 0.5) continue;
    out[key] = randomScalar(next);
  }

  return out;
};

const assertFramePreserved = (
  current: Record<string, unknown>,
  desired: Record<string, unknown>,
  merged: Record<string, unknown>,
): void => {
  for (const [key, value] of Object.entries(current)) {
    const patchValue = desired[key];

    if (patchValue === undefined) {
      assert.deepEqual(merged[key], value);
    } else if (
      isRecord(value) &&
      isRecord(patchValue) &&
      isRecord(merged[key])
    ) {
      assertFramePreserved(value, patchValue, merged[key]);
    }
  }
};

test("property: mergePatch satisfies right-identity, idempotence, frame, and purity (300 cases)", () => {
  const next = createPrng(0x20_26_12_26);

  for (let index = 0; index < 300; index += 1) {
    const current = randomRecord(next);
    const desired = randomRecord(next);
    const currentSnapshot = structuredClone(current);
    const desiredSnapshot = structuredClone(desired);

    // Right identity
    const identityMerged = mergePatch(current, {});
    assert.deepEqual(identityMerged, current);
    assert.equal(hasDrift(current, identityMerged), false);

    // Apply once vs twice (idempotence / right absorption)
    const once = mergePatch(current, desired);
    const twice = mergePatch(once, desired);
    assert.deepEqual(twice, once);
    assert.equal(hasDrift(once, twice), false);

    // Frame / non-interference on keys absent from desired
    assertFramePreserved(current, desired, once);

    // Purity / non-mutation
    assert.deepEqual(current, currentSnapshot);
    assert.deepEqual(desired, desiredSnapshot);
  }
});

test("property: mergePatch is associative on schema-compatible patches and documents kind-flip counterexample", () => {
  const next = createPrng(0x12_34_56_78);

  for (let index = 0; index < 300; index += 1) {
    const base = randomTypedRecord(next);
    const first = randomTypedRecord(next);
    const second = randomTypedRecord(next);

    assert.deepEqual(
      mergePatch(mergePatch(base, first), second),
      mergePatch(base, mergePatch(first, second)),
    );
  }

  // Explicit counterexample when first flips a record key to a scalar:
  const base = { a: { x: 1, y: 2 } };
  const flipToScalar = { a: 42 };
  const patchBack = { a: { x: 9 } };
  assert.deepEqual(mergePatch(mergePatch(base, flipToScalar), patchBack), {
    a: { x: 9 },
  });
  assert.deepEqual(mergePatch(base, mergePatch(flipToScalar, patchBack)), {
    a: { x: 9, y: 2 },
  });
});

test("mergePatch skips undefined and ignores prototype-polluting keys", () => {
  const current = {
    HardwareDecodingCodecs: ["h264", "vc1"],
    VaapiDevice: "/dev/dri/renderD128",
  };

  const desired = JSON.parse('{"__proto__":{"polluted":true}}') as Record<
    string,
    unknown
  >;

  const merged = mergePatch(current, {
    ...desired,
    HardwareDecodingCodecs: ["h264", "hevc", "vp9", "av1"],
    VaapiDevice: undefined,
  });

  assert.deepEqual(merged, {
    HardwareDecodingCodecs: ["h264", "hevc", "vp9", "av1"],
    VaapiDevice: "/dev/dri/renderD128",
  });
  assert.equal(({} as Record<string, unknown>)["polluted"], undefined);
});

test("property: diffMediaPaths converges in one step and is invariant to trailing slashes (300 cases)", () => {
  const next = createPrng(0x9a_bc_de_f0);

  const pool = [
    "/persist/media/movies",
    "/persist/media/tv",
    "/persist/media/music",
    "/persist/media/books",
    "/persist/media/extra",
    "/",
  ];

  const withRandomSlashes = (entry: string): string =>
    entry === "/" ? "/" : `${entry}${"/".repeat(randomInt(next, 3))}`;

  for (let index = 0; index < 300; index += 1) {
    const current = pool
      .filter(() => next() < 0.5)
      .map((entry) => withRandomSlashes(entry));

    const desired = pool
      .filter(() => next() < 0.5)
      .map((entry) => withRandomSlashes(entry));

    const firstDiff = diffMediaPaths(current, desired);
    const removeSet = new Set(firstDiff.toRemove);

    const afterApply = [
      ...current.filter((entry) => !removeSet.has(entry)),
      ...firstDiff.toAdd,
    ];

    assert.deepEqual(diffMediaPaths(afterApply, desired), {
      toAdd: [],
      toRemove: [],
    });
    assert.deepEqual(
      new Set(afterApply.map((entry) => normalizeMediaPath(entry))),
      new Set(desired.map((entry) => normalizeMediaPath(entry))),
    );
  }
});

test("property: isSameGuidSet is invariant to order, casing, and dashes (300 cases)", () => {
  const next = createPrng(0xca_fe_ba_be);
  const hex = "0123456789abcdef";

  const randomRawGuid = (): string =>
    Array.from({ length: 32 }, () => hex[randomInt(next, 16)] ?? "0").join("");

  const formatVariant = (raw: string): string => {
    const dashed =
      next() < 0.5
        ? `${raw.slice(0, 8)}-${raw.slice(8, 12)}-${raw.slice(12, 16)}-${raw.slice(16, 20)}-${raw.slice(20)}`
        : raw;

    return next() < 0.5 ? dashed.toUpperCase() : dashed.toLowerCase();
  };

  for (let index = 0; index < 300; index += 1) {
    const count = randomInt(next, 6);
    const base = Array.from({ length: count }, () => randomRawGuid());
    const shuffled = [...base].toSorted(() => next() - 0.5);
    const left = base.map((entry) => formatVariant(entry));
    const right = shuffled.map((entry) => formatVariant(entry));

    assert.equal(isSameGuidSet(left, left), true);
    assert.equal(isSameGuidSet(left, right), true);
    assert.equal(isSameGuidSet(right, left), true);

    const extra = [...right, formatVariant(randomRawGuid())];
    assert.equal(isSameGuidSet(left, extra), false);
  }

  // Reject non-string and duplicate entries so corrupted arrays trigger repair.
  assert.equal(isSameGuidSet(["abc", 123], ["abc"]), false);
  assert.equal(isSameGuidSet(["abc", "ABC"], ["abc"]), false);
});

test("readSecretFile handles raw secrets and key=value credential files", () => {
  const temporaryDirectory = mkdtempSync(
    path.join(os.tmpdir(), "jellyfin-guards-"),
  );

  withSyncCleanup(
    () => {
      const rawFile = path.join(temporaryDirectory, "api_key");
      writeFileSync(rawFile, "deadbeef0123456789\r\n");
      assert.equal(readSecretFile(rawFile), "deadbeef0123456789");

      const kvFile = path.join(temporaryDirectory, "samba");
      const sampleField = "tok";
      writeFileSync(kvFile, `username=yi\r\n${sampleField}=val=ue!\r\n`);
      assert.equal(readSecretFile(kvFile, { keyName: sampleField }), "val=ue!");
      assert.throws(
        () => readSecretFile(kvFile, { keyName: "missing" }),
        /missing missing=/,
      );

      const multilineFile = path.join(temporaryDirectory, "bad");
      writeFileSync(multilineFile, "line1\nline2\n");
      assert.throws(() => readSecretFile(multilineFile), /invalid single-line/);
    },
    () => {
      rmSync(temporaryDirectory, { force: true, recursive: true });
    },
  );
});
