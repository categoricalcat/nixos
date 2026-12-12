import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test, type TestContext } from "node:test";

import { dispatchTarget } from "./handlers.ts";
import {
  createRunContext,
  FAKE_HASH,
  hexToSri,
  nixpkgsPreamble,
  nixString,
  parseGotHash,
} from "./nix-fod.ts";
import { TARGETS } from "./targets.ts";
import { main } from "./update-hashes.ts";
import { hfLfsSha256, npmNodeTypesLatest } from "./upstreams.ts";

const digest = "a".repeat(64);
const sri = hexToSri(digest);
const mismatch = [
  "error: hash mismatch in fixed-output derivation '/nix/store/foo.drv':",
  "  likely URL: (unknown)",
  `  specified: ${FAKE_HASH}`,
  `        got: ${sri}`,
].join("\n");

function fakeCommand(root: string, name: string, script: string) {
  fs.writeFileSync(
    path.join(root, name),
    `#!${process.execPath}\n${script}\n`,
    { mode: 0o755 },
  );
}

function fixture(t: TestContext, name: string, contents: string) {
  const target = TARGETS.find((entry) => entry.name === name);
  assert.ok(target);
  const repositoryRoot = fs.mkdtempSync(
    path.join(os.tmpdir(), "hash-fixture-"),
  );
  t.after(() => fs.rmSync(repositoryRoot, { force: true, recursive: true }));
  t.mock.property(process, "env", { PATH: repositoryRoot });
  const file = path.join(repositoryRoot, target.path);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, contents);
  return {
    file,
    read: () => fs.readFileSync(file, "utf8"),
    repoRoot: repositoryRoot,
    run: (shouldRehash = false, isDryRun = false) =>
      dispatchTarget(target, {
        ...createRunContext({
          dryRun: isDryRun,
          rehash: shouldRehash,
          repoRoot: repositoryRoot,
        }),
        pythonAbi: () => "cp314",
      }),
  };
}

const failedProbe = `console.error(${JSON.stringify(mismatch)}); process.exitCode = 1;`;

test("FOD extraction requires a unique, canonical mismatch for the probe", () => {
  assert.equal(parseGotHash(mismatch), sri);

  for (const invalid of [
    `unrelated got: ${sri}`,
    mismatch.replace(FAKE_HASH, () => sri),
    mismatch.replace(sri, "sha256-AAAA"),
    `${mismatch}\n${mismatch}`,
    `${mismatch}\ngot: ${sri}`,
  ]) {
    assert.equal(parseGotHash(invalid), null);
  }
});

test("Nix expressions escape interpolation and select the root input, not a namesake", () => {
  assert.equal(nixString('a"${x}\\b'), '"a\\"\\${x}\\\\b"');
  const preamble = nixpkgsPreamble("/srv/${checkout}");
  assert.ok(preamble.includes("/srv/\\${checkout}"));
  assert.ok(preamble.includes("lock.nodes.${lock.root}.inputs.nixpkgs"));
  assert.ok(!preamble.includes("lock.nodes.nixpkgs.locked"));
});

test("sdcpp-webui ignores a cache hit for the old hash", async (t) => {
  const old = hexToSri("b".repeat(64));
  const block = `pnpmDeps = pkgs.fetchPnpmDeps { /* fetcherVersion = 3; */ fetcherVersion = 4; hash = "${old}"; };`;
  const { read, repoRoot, run } = fixture(t, "sdcpp-webui", block);
  fakeCommand(
    repoRoot,
    "nix",
    `if (process.argv.at(-1).includes("${FAKE_HASH}") && process.argv.at(-1).includes("fetcherVersion = 4;")) { ${failedProbe} }`,
  );
  const outcome = await run();
  assert.equal(outcome.status, "updated");
  assert.equal(
    read(),
    block.replace(old, () => sri),
  );
});

test("metadata clients reject malformed hex and integrity digests", async (t) => {
  t.mock.method(globalThis, "fetch", async () =>
    Response.json([{ lfs: { oid: "abc" } }]),
  );
  await assert.rejects(hfLfsSha256("owner/model", "file"), /sha256/i);
  t.mock.method(globalThis, "fetch", async () =>
    Response.json({
      dependencies: { "undici-types": "~8.9.0" },
      dist: { integrity: "sha512-AAAA" },
      version: "26.6.11",
      versions: { "8.9.0": { dist: { integrity: sri } } },
    }),
  );
  await assert.rejects(npmNodeTypesLatest(), /sha512/i);
});

test("GitHub hex assets reject malformed digests before writing", async (t) => {
  const block = `chords = { url = "https://example.invalid/old"; sha256 = "${digest}"; };`;
  const { read, run } = fixture(t, "free-midi-chords", block);
  t.mock.method(globalThis, "fetch", async () =>
    Response.json({
      assets: [
        {
          browser_download_url: "https://example.invalid/new",
          digest: "sha256:bad",
          name: "free-midi-chords-1.zip",
        },
      ],
      tag_name: "v1",
    }),
  );
  await assert.rejects(run(), /sha256/i);
  assert.equal(read(), block);
});

test("rehash preserves the exact undici pin; normal update resolves the highest patch", async (t) => {
  const block = `nodeTypesVersion = "26.6.11";
  nodeTypes = npmTarball "@types/node" nodeTypesVersion /* keep */ "${FAKE_HASH}";
  # npmTarball "undici-types" "8.9.4" "${sri}"
  undiciTypes = npmTarball "undici-types" "8.9.0" /* pinned */ "${FAKE_HASH}";`;
  const { read, run } = fixture(t, "node-types", block);
  const other = hexToSri("c".repeat(64));
  t.mock.method(globalThis, "fetch", async () =>
    Response.json({
      dependencies: { "undici-types": "~8.9.0" },
      dist: { integrity: sri },
      version: "26.6.11",
      versions: {
        "8.9.0": { dist: { integrity: sri } },
        "8.9.4": { dist: { integrity: other } },
      },
    }),
  );
  await run(true);
  assert.equal(
    read(),
    block.replaceAll(FAKE_HASH, () => sri),
  );
  const replay = await run(true);
  assert.equal(replay.status, "current");
  await run();
  assert.equal(
    read(),
    block
      .replace(FAKE_HASH, () => sri)
      .replace(FAKE_HASH, () => other)
      .replace("8.9.0", "8.9.4"),
  );
});

const hash = (url: string) =>
  `sha256-${createHash("sha256").update(url).digest("base64")}`;

test("rehash reads each raw URL at its own revision", async (t) => {
  const prefix =
    "https://raw.githubusercontent.com/SpicyMarinara/SillyTavern-Settings/";
  const first = `${prefix}${"a".repeat(40)}/Marinara%27s%20Essentials/Preset/Marinara%27s%20Spaghetti%20Recipe.json`;
  const second = `${prefix}${"b".repeat(40)}/Marinara%27s%20Essentials/Logit%20Bias/Marinara%27s%20Logit%20Bias.json`;
  const block = `presetBase = { url = "${first}"; hash = "old1"; bias = { url = "${second}"; hash = "old2"; }; };`;
  const { read, run } = fixture(t, "sillytavern-preset", block);
  t.mock.method(globalThis, "fetch", async (url: string) => new Response(url));
  await run(true);
  assert.equal(
    read(),
    block
      .replace("old1", () => hash(first))
      .replace("old2", () => hash(second)),
  );
});

const wheel = (abi: string, sha256: string) => ({
  digests: { sha256 },
  filename: `pkg-1-${abi}-${abi}-manylinux_2_28_x86_64.whl`,
  packagetype: "bdist_wheel",
  url: `https://example.invalid/${abi}`,
});

test("wheel rehash preserves the pinned URL; normal mode updates ABI at the same version", async (t) => {
  const previous = wheel("cp313", digest);
  const next = wheel("cp314", "d".repeat(64));
  const block = `unitypy = python3.pkgs.buildPythonPackage { version = "1"; src = fetchurl { url = "${previous.url}"; hash = "old"; }; };`;
  const { read, run } = fixture(t, "unitypy", block);
  const files = [next, previous];
  t.mock.method(globalThis, "fetch", async () =>
    Response.json({ releases: { "1": files } }),
  );
  await run(true);
  const pinned = block.replace("old", () => sri);
  assert.equal(read(), pinned);
  files.pop();
  await assert.rejects(run(true), /pinned/i);
  assert.equal(read(), pinned);
  await run();
  assert.equal(
    read(),
    block
      .replace(previous.url, () => next.url)
      .replace("old", () => hexToSri(next.digests.sha256)),
  );
});

test("rehash rejects substituted PyPI sdists without writing", async (t) => {
  const block =
    'tpk_ar = python3.pkgs.buildPythonPackage { version = "1"; src = fetchurl { url = "https://example.invalid/pin"; hash = "old"; }; };';
  const { read, run } = fixture(t, "tpk_ar", block);
  t.mock.method(globalThis, "fetch", async () =>
    Response.json({
      releases: {
        "1": [
          {
            digests: { sha256: digest },
            filename: "pkg.tar.gz",
            packagetype: "sdist",
            url: "https://example.invalid/other",
          },
        ],
      },
    }),
  );
  await assert.rejects(run(true), /pinned/i);
  assert.equal(read(), block);
});

test("release assets follow Nix URL order and reject duplicates", async (t) => {
  const base = "https://github.com/OpenSauce/rustortion/releases/download/v";
  const asset = (name: string, hex: string) => ({
    browser_download_url: `${base}2/${name}`,
    digest: `sha256:${hex}`,
    name,
  });
  const tar = asset(
    "rustortion-standalone-x86_64-unknown-linux-gnu.tar.xz",
    digest,
  );
  const zip = asset("Rustortion-linux-x86_64.zip", "b".repeat(64));
  const block = `version = "1"; release = "${base}\${version}"; srcs = [
    (fetchurl { url = "\${release}/${zip.name}"; sha256 = "old1"; })
    (fetchurl { url = "\${release}/${tar.name}"; sha256 = "old2"; })
  ];`;
  const { file, read, run } = fixture(t, "rustortion", block);
  t.mock.method(globalThis, "fetch", async () =>
    Response.json({ assets: [tar, zip], tag_name: "v2" }),
  );
  await run();
  assert.equal(
    read(),
    block
      .replace('"1"', '"2"')
      .replace("old1", "b".repeat(64))
      .replace("old2", () => digest),
  );
  const duplicate = block.replace(tar.name, () => zip.name);
  fs.writeFileSync(file, duplicate);
  await assert.rejects(run(), /asset/i);
  assert.equal(read(), duplicate);
});

test("tag rehash preserves a customized derivation name", async (t) => {
  const block =
    '"Audio/sfz/virtuosity-drums".source = pkgs.fetchFromGitHub { name = "custom"; tag = "v1"; hash = "old"; };';
  const { read, repoRoot, run } = fixture(t, "virtuosity-drums", block);
  fakeCommand(repoRoot, "nix", failedProbe);
  await run(true);
  assert.equal(
    read(),
    block.replace("old", () => sri),
  );
});

test("unknown targets cannot trigger a flake update", async (t) => {
  const { repoRoot } = fixture(t, "eslint-env", "");
  fakeCommand(
    repoRoot,
    "nix",
    'require("node:fs").writeFileSync("flake.lock", "changed");',
  );
  await assert.rejects(
    main(["--repo", repoRoot, "--flake", "typo"]),
    /Unknown target/,
  );
  assert.equal(fs.existsSync(path.join(repoRoot, "flake.lock")), false);
});

test("an edit made during a fetch survives a stale save", async (t) => {
  const block = `chords = { url = "https://example.invalid/old"; sha256 = "${"b".repeat(64)}"; };`;
  const { file, read, run } = fixture(t, "free-midi-chords", block);
  t.mock.method(globalThis, "fetch", async () => {
    fs.appendFileSync(file, "\n# user edit");
    return Response.json({
      assets: [
        {
          browser_download_url: "https://example.invalid/new",
          digest: `sha256:${digest}`,
          name: "free-midi-chords-1.zip",
        },
      ],
      tag_name: "v1",
    });
  });
  await assert.rejects(run(), /changed/i);
  assert.equal(read(), `${block}\n# user edit`);
});

test("npm dry-run predicts both changes and second replacement failure restores the pair", async (t) => {
  const block = 'npmDeps = fetchNpmDeps { name = "deps"; hash = "old"; };';
  const { file, read, repoRoot, run } = fixture(t, "eslint-env", block);
  const directory = path.dirname(file);
  const lock = path.join(directory, "package-lock.json");
  fs.writeFileSync(path.join(directory, "package.json"), "{}");
  fs.writeFileSync(lock, "before");
  fs.chmodSync(file, 0o600);
  fakeCommand(
    repoRoot,
    "npm",
    'require("node:fs").writeFileSync("package-lock.json", "after");',
  );
  fakeCommand(repoRoot, "nix", failedProbe);
  const preview = await run(false, true);
  assert.equal(preview.status, "would-update");
  assert.equal(read(), block);
  assert.equal(fs.readFileSync(lock, "utf8"), "before");
  const rename = fs.renameSync;
  let calls = 0;
  t.mock.method(fs, "renameSync", (from: fs.PathLike, to: fs.PathLike) => {
    calls += 1;
    if (calls === 2) throw new Error("injected rename failure");
    rename(from, to);
  });
  await assert.rejects(run(), /injected rename failure/);
  assert.equal(read(), block);
  assert.equal(fs.readFileSync(lock, "utf8"), "before");
  const applied = await run();
  assert.equal(applied.status, "updated");
  assert.equal(applied.detail, preview.detail);
  assert.equal(
    read(),
    block.replace("old", () => sri),
  );
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  assert.equal(fs.readFileSync(lock, "utf8"), "after");
  assert.deepEqual(
    new Set(fs.readdirSync(directory)),
    new Set(["default.nix", "package-lock.json", "package.json"]),
  );
});
