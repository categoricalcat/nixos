import assert from "node:assert/strict";
import { generateKeyPairSync, type KeyObject, sign } from "node:crypto";
import { test } from "node:test";

import {
  decideDeploy,
  type ExpectedHostPaths,
  parseFlakeRepository,
  parseNarinfo,
  verifySignedClosure,
} from "./deploy-gate.ts";
import {
  compareCodeUnit,
  type HydraBuild,
  type HydraEvaluation,
} from "./hydra.ts";

const SHA1 = "1".repeat(40);
const SHA2 = "2".repeat(40);

const makeKeyPair = (name: string) => {
  const { privateKey, publicKey } = generateKeyPairSync("ed25519");
  const spkiDer = publicKey.export({ format: "der", type: "spki" });
  const rawPublic = spkiDer.subarray(-32).toString("base64");
  return {
    name,
    privateKey,
    publicKeyString: `${name}:${rawPublic}`,
  };
};

const signNarinfo = (
  storePath: string,
  references: readonly string[],
  signer: { name: string; privateKey: KeyObject },
): string => {
  const narHash = "sha256:0j3arxq9s3scs19qrfl8hlwgx5q6h3c8x8z2ic1dlzr6b4v9mzrr";
  const narSize = "128";
  const sortedReferences = [...references].toSorted(compareCodeUnit);
  const fingerprint = `1;${storePath};${narHash};${narSize};${sortedReferences.join(",")}`;
  const signature = sign(
    null,
    Buffer.from(fingerprint, "utf8"),
    signer.privateKey,
  ).toString("base64");
  const referenceBasenames = sortedReferences.map((entry) =>
    entry.replace("/nix/store/", ""),
  );

  return [
    `StorePath: ${storePath}`,
    `URL: nar/fake.nar.zst`,
    "Compression: zstd",
    `NarHash: ${narHash}`,
    `NarSize: ${narSize}`,
    `References: ${referenceBasenames.join(" ")}`,
    `Sig: ${signer.name}:${signature}`,
    "",
  ].join("\n");
};

const storePath = (char: string, label: string): string =>
  `/nix/store/${char.repeat(32)}-${label}`;

const makeExpected = (host: string, prefix: string): ExpectedHostPaths => ({
  systemDrvPath: storePath(prefix, `nixos-${host}.drv`),
  systemOutPath: storePath(prefix, `nixos-${host}`),
  wrapperDrvPath: storePath(prefix, `deploy-${host}.drv`),
  wrapperOutPath: storePath(prefix, `deploy-${host}`),
});

const makeHostBuilds = (
  host: string,
  expected: ExpectedHostPaths,
  startId: number,
  status = 0,
): HydraBuild[] => [
  {
    buildoutputs: { out: { path: expected.systemOutPath } },
    buildstatus: status,
    drvpath: expected.systemDrvPath,
    finished: 1,
    id: startId,
    job: `nixos-${host}`,
  },
  {
    buildoutputs: { out: { path: expected.wrapperOutPath } },
    buildstatus: status,
    drvpath: expected.wrapperDrvPath,
    finished: 1,
    id: startId + 1,
    job: `deploy-${host}`,
  },
];

const mulberry32 = (seed: number) => {
  let state = seed;

  return () => {
    state = Math.trunc(state + 0x6d_2b_79_f5);
    let value = state;
    value = Math.imul(value ^ (value >>> 15), value | 1);
    value ^= value + Math.imul(value ^ (value >>> 7), value | 61);
    return ((value ^ (value >>> 14)) >>> 0) / 4_294_967_296;
  };
};

const shuffle = <T>(items: readonly T[], random: () => number): T[] => {
  const remaining = [...items];
  const picked: T[] = [];

  while (remaining.length > 0) {
    const [item] = remaining.splice(Math.floor(random() * remaining.length), 1);
    if (item !== undefined) picked.push(item);
  }

  return picked;
};

test("parseFlakeRepository normalizes .git suffix and slashes", () => {
  assert.equal(
    parseFlakeRepository(
      `git+http://127.0.0.1:24200/yi/nixos.git?ref=develop&rev=${SHA1}`,
    ),
    "yi/nixos",
  );
  assert.equal(
    parseFlakeRepository(`git+https://forgejo.aset.love/yi/nixos?rev=${SHA1}`),
    "yi/nixos",
  );
  assert.equal(parseFlakeRepository("not-a-url"), null);
});

test("verifySignedClosure accepts valid Ed25519 closure and rejects wrong key, tamper, or partial cache", () => {
  const trusted = makeKeyPair("nix-cache-1");
  const attacker = makeKeyPair("nix-cache-evil-1");
  const dependency = storePath("d", "dep");
  const top = storePath("e", "top");
  const narinfos = new Map<string, null | string>([
    [dependency, signNarinfo(dependency, [], trusted)],
    [top, signNarinfo(top, [dependency], trusted)],
  ]);

  assert.equal(parseNarinfo(narinfos.get(top) ?? "")?.storePath, top);
  assert.deepEqual(
    verifySignedClosure([top], narinfos, [trusted.publicKeyString]),
    { checked: 2, ok: true, reason: null },
  );

  // Wrong signing key rejected.
  assert.equal(
    verifySignedClosure([top], narinfos, [attacker.publicKeyString]).ok,
    false,
  );

  // Tampered NarSize breaks signature.
  const tampered = new Map(narinfos);
  tampered.set(
    top,
    (narinfos.get(top) ?? "").replace("NarSize: 128", "NarSize: 999"),
  );
  assert.equal(
    verifySignedClosure([top], tampered, [trusted.publicKeyString]).ok,
    false,
  );

  // Partial cache: top exists and is signed, transitive dep missing -> rejected.
  const partial = new Map<string, null | string>([
    [dependency, null],
    [top, signNarinfo(top, [dependency], trusted)],
  ]);
  const partialResult = verifySignedClosure([top], partial, [
    trusted.publicKeyString,
  ]);
  assert.equal(partialResult.ok, false);
  assert.match(partialResult.reason ?? "", /missing cached narinfo/);
});

test("wrong SHA with identical outputs and wrong repository both fail closed", () => {
  const signer = makeKeyPair("nix-cache-1");
  const expected = makeExpected("yifuwuqi", "a");
  const narinfos = new Map<string, null | string>([
    [expected.systemDrvPath, signNarinfo(expected.systemDrvPath, [], signer)],
    [expected.systemOutPath, signNarinfo(expected.systemOutPath, [], signer)],
    [expected.wrapperDrvPath, signNarinfo(expected.wrapperDrvPath, [], signer)],
    [expected.wrapperOutPath, signNarinfo(expected.wrapperOutPath, [], signer)],
  ]);
  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 10 },
  ];
  const buildsByEvaluation = new Map<number, HydraBuild[]>([
    [10, makeHostBuilds("yifuwuqi", expected, 1)],
  ]);

  // Wrong SHA with identical expected outputs.
  const wrongSha = decideDeploy({
    buildsByEvaluation,
    evaluations,
    expectedByHost: { yifuwuqi: expected },
    hosts: ["yifuwuqi"],
    narinfos,
    repository: "yi/nixos",
    revision: SHA2,
    trustedPublicKeys: [signer.publicKeyString],
  });
  assert.equal(wrongSha.hosts["yifuwuqi"]?.ok, false);
  assert.equal(wrongSha.hosts["yifuwuqi"]?.evalId, null);

  // Wrong repository with identical SHA and outputs.
  const wrongRepository = decideDeploy({
    buildsByEvaluation,
    evaluations,
    expectedByHost: { yifuwuqi: expected },
    hosts: ["yifuwuqi"],
    narinfos,
    repository: "other/nixos",
    revision: SHA1,
    trustedPublicKeys: [signer.publicKeyString],
  });
  assert.equal(wrongRepository.hosts["yifuwuqi"]?.ok, false);
});

test("mixed host success isolates failed, missing-wrapper, and partial-cache hosts", () => {
  const signer = makeKeyPair("nix-cache-1");
  const dependency = storePath("9", "shared-dep");
  const expGood = makeExpected("yitaishi", "a");
  const expPartial = makeExpected("yirukou", "b");
  const expFailed = makeExpected("yixiaoqing", "c");
  const expMissingWrapper = makeExpected("yifuwuqi", "d");

  const narinfos = new Map<string, null | string>([
    [dependency, signNarinfo(dependency, [], signer)],
    [expFailed.systemDrvPath, signNarinfo(expFailed.systemDrvPath, [], signer)],
    [expFailed.systemOutPath, signNarinfo(expFailed.systemOutPath, [], signer)],
    [
      expFailed.wrapperDrvPath,
      signNarinfo(expFailed.wrapperDrvPath, [], signer),
    ],
    [
      expFailed.wrapperOutPath,
      signNarinfo(expFailed.wrapperOutPath, [], signer),
    ],
    [expGood.systemDrvPath, signNarinfo(expGood.systemDrvPath, [], signer)],
    [
      expGood.systemOutPath,
      signNarinfo(expGood.systemOutPath, [dependency], signer),
    ],
    [expGood.wrapperDrvPath, signNarinfo(expGood.wrapperDrvPath, [], signer)],
    [
      expGood.wrapperOutPath,
      signNarinfo(expGood.wrapperOutPath, [expGood.systemOutPath], signer),
    ],
    [
      expPartial.systemDrvPath,
      signNarinfo(expPartial.systemDrvPath, [], signer),
    ],
    // Partial cache for yirukou: top-level system exists, transitive missing dep does not.
    [
      expPartial.systemOutPath,
      signNarinfo(
        expPartial.systemOutPath,
        [storePath("0", "missing-dep")],
        signer,
      ),
    ],
    [
      expPartial.wrapperDrvPath,
      signNarinfo(expPartial.wrapperDrvPath, [], signer),
    ],
    [
      expPartial.wrapperOutPath,
      signNarinfo(expPartial.wrapperOutPath, [], signer),
    ],
  ]);

  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 42 },
  ];
  const [missingWrapperSystem] = makeHostBuilds(
    "yifuwuqi",
    expMissingWrapper,
    30,
  );
  const allBuilds: HydraBuild[] = [
    ...makeHostBuilds("yitaishi", expGood, 1),
    ...makeHostBuilds("yirukou", expPartial, 10),
    ...makeHostBuilds("yixiaoqing", expFailed, 20, 1),
    ...(missingWrapperSystem === undefined ? [] : [missingWrapperSystem]),
  ];

  const decision = decideDeploy({
    buildsByEvaluation: new Map([[42, allBuilds]]),
    evaluations,
    expectedByHost: {
      yifuwuqi: expMissingWrapper,
      yirukou: expPartial,
      yitaishi: expGood,
      yixiaoqing: expFailed,
    },
    hosts: ["yitaishi", "yirukou", "yixiaoqing", "yifuwuqi"],
    narinfos,
    repository: "yi/nixos",
    revision: SHA1,
    trustedPublicKeys: [signer.publicKeyString],
  });

  assert.equal(decision.hosts["yitaishi"]?.ok, true);
  assert.equal(decision.hosts["yitaishi"]?.toplevel, expGood.systemOutPath);
  assert.equal(decision.hosts["yitaishi"]?.wrapper, expGood.wrapperOutPath);

  assert.equal(decision.hosts["yirukou"]?.ok, false);
  assert.match(
    decision.hosts["yirukou"]?.reason ?? "",
    /missing cached narinfo/,
  );

  assert.equal(decision.hosts["yixiaoqing"]?.ok, false);
  assert.match(decision.hosts["yixiaoqing"]?.reason ?? "", /failed/);

  assert.equal(decision.hosts["yifuwuqi"]?.ok, false);
  assert.match(
    decision.hosts["yifuwuqi"]?.reason ?? "",
    /missing Hydra job deploy-yifuwuqi/,
  );
});

test("ambiguous evaluations disagreeing on a host block that host", () => {
  const signer = makeKeyPair("nix-cache-1");
  const expected = makeExpected("yifuwuqi", "a");
  const narinfos = new Map<string, null | string>([
    [expected.systemDrvPath, signNarinfo(expected.systemDrvPath, [], signer)],
    [expected.systemOutPath, signNarinfo(expected.systemOutPath, [], signer)],
    [expected.wrapperDrvPath, signNarinfo(expected.wrapperDrvPath, [], signer)],
    [expected.wrapperOutPath, signNarinfo(expected.wrapperOutPath, [], signer)],
  ]);
  const evaluations: HydraEvaluation[] = [
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 10 },
    { flake: `git+http://127.0.0.1:24200/yi/nixos?rev=${SHA1}`, id: 11 },
  ];
  const buildsByEvaluation = new Map<number, HydraBuild[]>([
    [10, makeHostBuilds("yifuwuqi", expected, 1, 1)],
    [11, makeHostBuilds("yifuwuqi", expected, 3, 0)],
  ]);

  const decision = decideDeploy({
    buildsByEvaluation,
    evaluations,
    expectedByHost: { yifuwuqi: expected },
    hosts: ["yifuwuqi"],
    narinfos,
    repository: "yi/nixos",
    revision: SHA1,
    trustedPublicKeys: [signer.publicKeyString],
  });
  assert.equal(decision.hosts["yifuwuqi"]?.ok, false);
  assert.match(decision.hosts["yifuwuqi"]?.reason ?? "", /ambiguous/);
});

test("property: replaying API fixtures in any order with duplicates yields identical deploy decisions", () => {
  const random = mulberry32(0x20_26_12_18);
  const signer = makeKeyPair("nix-cache-1");
  const expA = makeExpected("yitaishi", "a");
  const expB = makeExpected("yifuwuqi", "b");
  const narinfos = new Map<string, null | string>([
    [expA.systemDrvPath, signNarinfo(expA.systemDrvPath, [], signer)],
    [expA.systemOutPath, signNarinfo(expA.systemOutPath, [], signer)],
    [expA.wrapperDrvPath, signNarinfo(expA.wrapperDrvPath, [], signer)],
    [expA.wrapperOutPath, signNarinfo(expA.wrapperOutPath, [], signer)],
    [expB.systemDrvPath, signNarinfo(expB.systemDrvPath, [], signer)],
    [expB.systemOutPath, signNarinfo(expB.systemOutPath, [], signer)],
    [expB.wrapperDrvPath, signNarinfo(expB.wrapperDrvPath, [], signer)],
    [expB.wrapperOutPath, signNarinfo(expB.wrapperOutPath, [], signer)],
  ]);

  const evaluation1: HydraEvaluation = {
    flake: `git+http://127.0.0.1:24200/yi/nixos?ref=develop&rev=${SHA1}`,
    id: 10,
  };
  const evaluation2: HydraEvaluation = {
    flake: `git+http://127.0.0.1:24200/yi/nixos?ref=main&rev=${SHA1}`,
    id: 12,
  };
  const evaluationOther: HydraEvaluation = {
    flake: `git+http://127.0.0.1:24200/yi/nixos?ref=develop&rev=${SHA2}`,
    id: 13,
  };
  const buildsA = makeHostBuilds("yitaishi", expA, 1, 0);
  const buildsB = makeHostBuilds("yifuwuqi", expB, 3, 1);
  const combined = [...buildsA, ...buildsB];
  const baseInput = {
    buildsByEvaluation: new Map<number, HydraBuild[]>([
      [10, combined],
      [12, combined],
      [13, makeHostBuilds("yitaishi", expA, 9, 0)],
    ]),
    evaluations: [evaluation1, evaluation2, evaluationOther],
    expectedByHost: { yifuwuqi: expB, yitaishi: expA },
    hosts: ["yitaishi", "yifuwuqi"],
    narinfos,
    repository: "yi/nixos",
    revision: SHA1,
    trustedPublicKeys: [signer.publicKeyString],
  };
  const baseline = decideDeploy(baseInput);
  assert.equal(baseline.hosts["yitaishi"]?.ok, true);
  assert.equal(baseline.hosts["yifuwuqi"]?.ok, false);

  for (let index = 0; index < 100; index += 1) {
    const replayed = decideDeploy({
      ...baseInput,
      buildsByEvaluation: new Map<number, HydraBuild[]>([
        [10, shuffle([...combined, ...combined], random)],
        [12, shuffle([...combined, ...combined], random)],
        [13, makeHostBuilds("yitaishi", expA, 9, 0)],
      ]),
      evaluations: shuffle(
        [evaluation1, evaluation2, evaluationOther, evaluation1, evaluation2],
        random,
      ),
    });
    assert.deepEqual(replayed, baseline);
  }
});
