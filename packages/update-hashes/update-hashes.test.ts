// Unit, regression, and seeded property/law tests for update-hashes.

import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";

import type { Target } from "./targets.ts";

import { checkCoverage, scanActiveHashes } from "./coverage.ts";
import {
  goModulesExpression,
  hexToSri,
  nixPath,
  parseGotHash,
  sriToHex,
} from "./nix-fod.ts";
import {
  extractBlock,
  readField,
  replaceAllFields,
  replaceField,
  replaceFields,
  replaceOnce,
  stripNixComments,
} from "./rewrite.ts";
import {
  compareVersionParts,
  isMatchingWheel,
  isPrerelease,
  resolveSemverRange,
  selectPypiWheel,
} from "./semver.ts";
import { selectTargets } from "./update-hashes.ts";

const HEX_CHARS = "0123456789abcdefABCDEF";
const VALID_SRI_A = "sha256-vXKasIkDFIfnMxEANARarqkd/Gnb0RwOezk/UUnkdAk=";
const VALID_SRI_B = "sha256-DUxn/nK8XFotJTXnL3iaaiCI2u2Oh6xDttFBSlLjbmk=";

function createRng(seed: number): () => number {
  let state = seed >>> 0;

  return () => {
    state = (Math.imul(state, 1_664_525) + 1_013_904_223) >>> 0;
    return state;
  };
}

function randomHex(nextInt: () => number, length: number): string {
  let output = "";

  for (let index = 0; index < length; index += 1) {
    output += HEX_CHARS[nextInt() % HEX_CHARS.length] ?? "0";
  }

  return output;
}

function randomVersion(nextInt: () => number): string {
  const parts: number[] = [];
  const count = 1 + (nextInt() % 4);

  for (let index = 0; index < count; index += 1) {
    parts.push(nextInt() % 25);
  }

  const prefix = nextInt() % 2 === 0 ? "v" : "";
  return `${prefix}${parts.join(".")}`;
}

test("hex <-> SRI codecs satisfy roundtrip law over 200 SHA-256 and 200 SHA-512 digests and reject malformed inputs", () => {
  const nextInt = createRng(0x5e_ed_25_60);

  for (let iteration = 0; iteration < 200; iteration += 1) {
    const hex256 = randomHex(nextInt, 64);
    const sri256 = hexToSri(hex256, "sha256");
    assert.ok(sri256.startsWith("sha256-"));
    assert.equal(sriToHex(sri256), hex256.toLowerCase());
    assert.equal(hexToSri(sriToHex(sri256), "sha256"), sri256);

    const hex512 = randomHex(nextInt, 128);
    const sri512 = hexToSri(hex512, "sha512");
    assert.ok(sri512.startsWith("sha512-"));
    assert.equal(sriToHex(sri512), hex512.toLowerCase());
    assert.equal(hexToSri(sriToHex(sri512), "sha512"), sri512);
  }

  assert.throws(() => hexToSri("deadbeef"));
  assert.throws(() => hexToSri("z".repeat(64)));
  assert.throws(() => sriToHex("md5-AAAA"));
  assert.throws(() => sriToHex("sha256-not-valid-length"));
  assert.throws(() =>
    sriToHex("sha256-vXKasIkDFIfnMxEANARarqkd/Gnb0RwOezk/UUnkdAl="),
  );
});

test("compareVersionParts satisfies preorder laws across 200 generated version triples", () => {
  const nextInt = createRng(0x5e_ed_12_34);

  for (let iteration = 0; iteration < 200; iteration += 1) {
    const a = randomVersion(nextInt);
    const b = randomVersion(nextInt);
    const c = randomVersion(nextInt);

    assert.equal(compareVersionParts(a, a), 0);
    assert.equal(
      Math.sign(compareVersionParts(a, b)),
      -Math.sign(compareVersionParts(b, a)),
    );

    if (compareVersionParts(a, b) <= 0 && compareVersionParts(b, c) <= 0) {
      assert.ok(compareVersionParts(a, c) <= 0);
    }
  }
});

test("parseGotHash extracts SRI hash from Nix/Lix FOD mismatch output", () => {
  const stderr = [
    "error: hash mismatch in fixed-output derivation '/nix/store/foo.drv':",
    "         specified: sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
    `            got:    ${VALID_SRI_A}`,
  ].join("\n");
  assert.equal(parseGotHash(stderr), VALID_SRI_A);
  assert.equal(parseGotHash("unrelated error"), null);
});

test("resolveSemverRange supports tilde, caret, 0.x, partial versions, unions, and comparators", () => {
  const versions = [
    "0.0.2",
    "0.0.3",
    "0.0.4",
    "0.2.3",
    "0.2.9",
    "0.3.0",
    "7.16.0",
    "7.16.5",
    "8.8.0",
    "8.9.0",
    "8.9.4",
    "8.9.5-rc.1",
    "8.10.0",
    "9.0.0",
  ];
  assert.equal(resolveSemverRange(versions, "~8.9.0"), "8.9.4");
  assert.equal(resolveSemverRange(versions, "~8.9"), "8.9.4");
  assert.equal(resolveSemverRange(versions, "^8.9"), "8.10.0");
  assert.equal(resolveSemverRange(versions, "^0.2.3"), "0.2.9");
  assert.equal(resolveSemverRange(versions, "^0.0.3"), "0.0.3");
  assert.equal(resolveSemverRange(versions, "~7.16.0 || ~8.9.0"), "8.9.4");
  assert.equal(resolveSemverRange(versions, "8.9.0"), "8.9.0");
  assert.equal(resolveSemverRange(versions, ">=8.9.0 <8.10.0"), "8.9.4");
  assert.throws(() => resolveSemverRange(versions, ">=10.0.0"));
  assert.throws(() => resolveSemverRange(versions, " ".repeat(3)));
});

test("selectPypiWheel rejects cp314t free-threaded wheels, PEP-440 a/b prereleases, and yanked files", () => {
  const digestOk = "1".repeat(64);
  assert.equal(
    isMatchingWheel("pkg-1.0-cp314-cp314t-manylinux_2_28_x86_64.whl", "cp314"),
    false,
  );
  assert.equal(
    isMatchingWheel("pkg-1.0-cp38-abi3-manylinux_2_28_x86_64.whl", "cp314"),
    true,
  );
  assert.equal(
    isMatchingWheel("pkg-1.0-cp315-abi3-manylinux_2_28_x86_64.whl", "cp314"),
    false,
  );
  assert.equal(isMatchingWheel("pkg-1.0-py2.py3-none-any.whl", "cp314"), true);
  assert.equal(isPrerelease("1.26.0a1"), true);
  assert.equal(isPrerelease("1.26.0b2"), true);
  assert.equal(isPrerelease("1.25.4"), false);

  const releases = {
    "1.25.4": [
      {
        digests: { sha256: "9".repeat(64) },
        filename: "unitypy-1.25.4-cp314-cp314t-manylinux_2_28_x86_64.whl",
        packagetype: "bdist_wheel",
        url: "https://example.invalid/1.25.4-cp314t.whl",
      },
      {
        digests: { sha256: digestOk },
        filename: "unitypy-1.25.4-cp314-cp314-manylinux_2_28_x86_64.whl",
        packagetype: "bdist_wheel",
        url: "https://example.invalid/1.25.4-cp314.whl",
      },
    ],
    "1.25.5": [
      {
        digests: { sha256: "3".repeat(64) },
        filename: "unitypy-1.25.5-cp314-cp314-manylinux_2_28_x86_64.whl",
        packagetype: "bdist_wheel",
        url: "https://example.invalid/1.25.5-yanked.whl",
        yanked: true,
      },
    ],
    "1.26.0a1": [
      {
        digests: { sha256: "4".repeat(64) },
        filename: "unitypy-1.26.0a1-cp314-cp314-manylinux_2_28_x86_64.whl",
        packagetype: "bdist_wheel",
        url: "https://example.invalid/1.26.0a1-cp314.whl",
      },
    ],
  };
  const wheel = selectPypiWheel(releases, "cp314");
  assert.equal(wheel.version, "1.25.4");
  assert.equal(wheel.url, "https://example.invalid/1.25.4-cp314.whl");
  assert.equal(wheel.sri, hexToSri(digestOk));

  const yankedAllowed = selectPypiWheel(releases, "cp314", {
    allowYanked: true,
  });
  assert.equal(yankedAllowed.version, "1.25.5");
});

test("rewrite helpers satisfy read-after-write, identity, and overwrite idempotence laws", () => {
  const nextInt = createRng(0x5e_ed_ca_fe);
  const template = 'pkg = {\n  version = "1.0.0";\n  hash = "sha256-old";\n};';

  for (let iteration = 0; iteration < 200; iteration += 1) {
    const v1 = `val-${nextInt()}`;
    const v2 = `val-${nextInt()}`;
    const once = replaceField(template, "version", v1);
    assert.equal(readField(once, "version"), v1);
    assert.equal(
      replaceField(once, "version", readField(once, "version")),
      once,
    );
    assert.equal(
      replaceField(once, "version", v2),
      replaceField(template, "version", v2),
    );
  }

  assert.equal(
    replaceFields(template, { hash: "sha256-new", version: "2.0.0" }),
    'pkg = {\n  version = "2.0.0";\n  hash = "sha256-new";\n};',
  );
  assert.equal(
    replaceAllFields(
      'srcs = [ (fetchurl { sha256 = "aaa"; }) (fetchurl { sha256 = "bbb"; }) ];',
      "sha256",
      ["111", "222"],
    ),
    'srcs = [ (fetchurl { sha256 = "111"; }) (fetchurl { sha256 = "222"; }) ];',
  );
  assert.throws(() =>
    replaceOnce(template, /missing/, () => "x", "missing pattern"),
  );
  assert.throws(() =>
    replaceOnce("a = 1; a = 2;", /a = \d/, () => "x", "duplicate pattern"),
  );
});

test("extractBlock and stripNixComments handle multiline strings, block comments, and interpolations", () => {
  const sample = [
    "let",
    "  a = {",
    '    url = "https://example.invalid/${({ k = "v"; }).k}/file#frag";',
    "    script = ''",
    "      if true; then echo '''{''$not-brace}'''; fi",
    "      ${({ nested = 1; }).nested}",
    "    '';",
    "    /* multiline comment with {",
    `       hash = "${VALID_SRI_B}";`,
    "    */",
    `    hash = "${VALID_SRI_A}";#trailing-comment`,
    "  };",
    "  b = {",
    `    hash = "${VALID_SRI_B}";`,
    "  };",
    "in a",
  ].join("\n");
  const target: Target = {
    hashCount: 1,
    kind: "static_fetch",
    name: "a",
    path: "sample.nix",
    startMarker: "a = {",
  };
  const span = extractBlock(sample, target);
  assert.equal(readField(span.block, "hash"), VALID_SRI_A);
  const replaced = replaceField(span.block, "hash", "sha256-new");
  assert.equal(readField(replaced, "hash"), "sha256-new");
  assert.ok(
    replaced.includes(
      `/* multiline comment with {\n       hash = "${VALID_SRI_B}";`,
    ),
  );

  const stripped = stripNixComments(sample);
  assert.equal(stripped.length, sample.length);
  const found = scanActiveHashes(sample);
  assert.equal(found.length, 2);
  assert.equal(found[0]?.line, 11);
  assert.equal(found[0]?.hash, VALID_SRI_A);
  assert.equal(found[1]?.line, 14);
  assert.equal(found[1]?.hash, VALID_SRI_B);
});

test("only active, complete anchors and fields participate in edits", () => {
  const target: Target = {
    endMarker: "vendorHash =",
    hashCount: 2,
    kind: "static_fetch",
    name: "pkg",
    path: "pkg.nix",
    startMarker: "pkg = {",
  };
  const live = [
    "pkg = {",
    "  description = ''hash = \"decoy\"; vendorHash = \"decoy\";'';",
    '  label = "${({ hash = "nested"; }).hash}";',
    '  previous-hash = "untouched";',
    '  # vendorHash = "ignored";',
    '  src = { "hash" = "real"; };',
    '  vendorHash = "vendor";',
  ].join("\n");
  const sample = `# pkg = {\nother-pkg = {};\ntext = ''pkg = {'';\n${live}\n};`;
  const { block } = extractBlock(sample, target);
  assert.equal(block, live);
  assert.equal(readField(block, "hash"), "real");
  assert.equal(
    replaceField(block, "hash", "changed"),
    live.replace('"real"', '"changed"'),
  );
  assert.throws(() => extractBlock(`${sample}\n${live}`, target), /multiple/);
});

test("generated edits preserve comments, trivia and escaped string payloads", () => {
  const next = createRng(0x55_88_ee_ff);
  const gaps = [
    " ",
    "\n",
    " /* keep */ ",
    " # comment\n",
    " /* line\nbreak */ ",
  ];
  const gap = () => gaps[next() % gaps.length];

  for (let index = 0; index < 200; index += 1) {
    const block = `hash${gap()}=${gap()}"old"${gap()};`;
    const prefix = `value-${next()}-`;
    const value = `${prefix}\${notCode}"\\`;
    assert.equal(replaceField(block, "hash", readField(block, "hash")), block);
    const changed = replaceField(block, "hash", value);
    assert.equal(
      changed,
      block.replace('"old"', () => `"${prefix}\\\${notCode}\\"\\\\"`),
    );
    assert.equal(readField(changed, "hash"), value);
    assert.equal(replaceField(changed, "hash", value), changed);
  }
});

test("multiline hex and positional npm hashes retain value line numbers", () => {
  const hex = "c".repeat(64);
  const text = [
    `x = ''hash = "${VALID_SRI_A}";'';`,
    `"sha256" /* keep */ =`,
    `  "${hex}";`,
    `npmTarball "undici-types" "1.2.3"`,
    `  "${VALID_SRI_B}";`,
  ].join("\n");
  assert.deepEqual(scanActiveHashes(text), [
    { hash: hex, line: 3 },
    { hash: VALID_SRI_B, line: 5 },
  ]);
});

test("checkCoverage rejects unregistered hashes, overlapping spans, block mismatches, and duplicate names", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "update-hashes-cov-"));

  try {
    fs.writeFileSync(
      path.join(root, "ok.nix"),
      `outer = {\n  inner = { hash = "${VALID_SRI_A}"; };\n  other = { hash = "${VALID_SRI_B}"; };\n};\n`,
      "utf8",
    );
    fs.writeFileSync(
      path.join(root, "extra.nix"),
      `rogue = { hash = "${VALID_SRI_B}"; };\n`,
      "utf8",
    );
    fs.writeFileSync(
      path.join(root, "multiline.nix"),
      `rogue = { sha256 =\n "${"b".repeat(64)}"; };\n`,
      "utf8",
    );
    const registered: readonly Target[] = [
      {
        hashCount: 1,
        kind: "static_fetch",
        name: "outer",
        path: "ok.nix",
        startMarker: "outer = {",
      },
      {
        hashCount: 1,
        kind: "static_fetch",
        name: "outer",
        path: "ok.nix",
        startMarker: "inner = {",
      },
    ];
    const issues = checkCoverage(root, registered);
    assert.ok(issues.some((issue) => issue.includes("Duplicate target name")));
    assert.ok(
      issues.some((issue) => issue.includes("overlapping target spans")),
    );
    assert.ok(
      issues.some((issue) =>
        issue.includes("expected 1 hash(es) in block, found 2"),
      ),
    );
    assert.ok(issues.some((issue) => issue.includes("extra.nix")));
    assert.ok(
      issues.some(
        (issue) => issue.includes("multiline.nix") && issue.includes("L2"),
      ),
    );
  } finally {
    fs.rmSync(root, { force: true, recursive: true });
  }
});

test("nixPath, goModulesExpression, and selectTargets enforce path safety and deduplication", () => {
  assert.equal(
    nixPath("/srv/path with spaces/pkg"),
    '(/. + "/srv/path with spaces/pkg")',
  );
  assert.throws(() => nixPath("relative/path"));

  const callPackageExpression = goModulesExpression({
    go: { kind: "callPackage", path: "packages/tpm-fido2" },
    repoRoot: "/srv/my repo",
    sourceExpression: "src",
    vendorHash: VALID_SRI_A,
    version: "1.0.0",
  });
  assert.ok(
    callPackageExpression.includes('(/. + "/srv/my repo/packages/tpm-fido2")'),
  );

  const overrideWithPatches = goModulesExpression({
    go: { attribute: "tailscale", clearPatches: true, kind: "override" },
    repoRoot: "/srv/repo",
    sourceExpression: "src",
    vendorHash: VALID_SRI_A,
    version: "1.106.4",
  });
  assert.ok(overrideWithPatches.includes("patches = [ ];"));

  const overrideDefault = goModulesExpression({
    go: { attribute: "foo", kind: "override" },
    repoRoot: "/srv/repo",
    sourceExpression: "src",
    vendorHash: VALID_SRI_A,
    version: "1.0.0",
  });
  assert.equal(overrideDefault.includes("patches = [ ];"), false);

  assert.throws(() =>
    goModulesExpression({
      go: { attribute: "bad;attr", kind: "override" },
      repoRoot: "/srv/repo",
      sourceExpression: "src",
      vendorHash: VALID_SRI_A,
      version: "1.0.0",
    }),
  );

  const selected = selectTargets(["soularr", "soularr", "fsb5"], {
    includeStatic: false,
    rehash: false,
  });
  assert.deepEqual(
    selected.map((target) => target.name),
    ["soularr", "fsb5"],
  );
  const defaultTargets = selectTargets([], {
    includeStatic: false,
    rehash: false,
  });
  assert.ok(defaultTargets.every((target) => target.kind !== "static_fetch"));
});
