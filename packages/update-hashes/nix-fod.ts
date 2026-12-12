// Nix FOD hash resolution, validated hash codecs, and locked-nixpkgs evaluation.

import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

import type { FetcherKind, GoBuildSpec, HashFormat } from "./targets.ts";

export const FAKE_HASH = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";

const MISMATCH = "hash mismatch in fixed-output derivation";
const SPECIFIED = /^specified:\s+(\S+)$/;
const GOT = /^got:\s+(\S+)$/;
const HEX_REGEX = /^[0-9a-fA-F]+$/;
const SRI_REGEX = /^(sha256|sha512)-([A-Za-z0-9+/]+=*)$/;
const NIX_ATTR_REGEX = /^[A-Za-z_][A-Za-z0-9_-]*$/;

const HEX_LENGTH_BY_ALGORITHM: Readonly<Record<"sha256" | "sha512", number>> = {
  sha256: 64,
  sha512: 128,
};

export interface CommandResult {
  readonly status: number;
  readonly stderr: string;
  readonly stdout: string;
}

export interface RunContext {
  readonly dryRun: boolean;
  readonly pythonAbi: () => string;
  readonly rehash: boolean;
  readonly repoRoot: string;
}

export interface UpdateOutcome {
  readonly detail: string;
  readonly name: string;
  readonly status: "current" | "skipped" | "updated" | "would-update";
  readonly warnings?: readonly string[];
}

export function createRunContext(options: {
  dryRun?: boolean;
  rehash?: boolean;
  repoRoot: string;
}): RunContext {
  let cachedPythonAbi: string | undefined;

  return {
    dryRun: options.dryRun ?? false,
    pythonAbi(): string {
      if (cachedPythonAbi === undefined) {
        const version = evalRaw(options.repoRoot, "pkgs.python3.pythonVersion");
        const [major, minor] = version.split(".", 2);

        if (!major || !minor) {
          throw new Error(`Unexpected pkgs.python3.pythonVersion: ${version}`);
        }

        cachedPythonAbi = `cp${major}${minor}`;
      }

      return cachedPythonAbi;
    },
    rehash: options.rehash ?? false,
    repoRoot: options.repoRoot,
  };
}

export const nixString = (value: string): string =>
  JSON.stringify(value).replaceAll("$", String.raw`\$`);

export function hexToSri(
  hexDigest: string,
  algorithm: "sha256" | "sha512" = "sha256",
): string {
  return `${algorithm}-${Buffer.from(validateHex(hexDigest, algorithm), "hex").toString("base64")}`;
}

export function nixPath(absolutePath: string): string {
  if (!path.isAbsolute(absolutePath)) {
    throw new Error(`nixPath requires an absolute path: ${absolutePath}`);
  }

  return `(/. + ${nixString(absolutePath)})`;
}

export function sriToHex(sri: string): string {
  const match = SRI_REGEX.exec(sri);

  if (!match?.[1] || !match[2]) {
    throw new Error(`Invalid SRI hash: ${sri}`);
  }

  const algorithm = match[1] === "sha512" ? "sha512" : "sha256";
  const payload = match[2];
  const decoded = Buffer.from(payload, "base64");
  const expectedBytes = HEX_LENGTH_BY_ALGORITHM[algorithm] / 2;

  if (
    decoded.length !== expectedBytes ||
    decoded.toString("base64") !== payload
  ) {
    throw new Error(`Malformed ${algorithm} SRI payload: ${sri}`);
  }

  return decoded.toString("hex");
}

export function validateHex(
  hexDigest: string,
  algorithm: "sha256" | "sha512" = "sha256",
): string {
  const expectedLength = HEX_LENGTH_BY_ALGORITHM[algorithm];

  if (hexDigest.length !== expectedLength || !HEX_REGEX.test(hexDigest)) {
    throw new Error(
      `Invalid ${algorithm} hex digest (expected ${expectedLength} hex chars): ${hexDigest}`,
    );
  }

  return hexDigest.toLowerCase();
}

export const formatHash = (sri: string, format: HashFormat = "sri"): string =>
  format === "hex" ? sriToHex(sri) : sri;

export const statusLabel = (
  isChanged: boolean,
  context: RunContext,
): UpdateOutcome["status"] => {
  if (!isChanged) return "current";
  return context.dryRun ? "would-update" : "updated";
};

export const parseGotHash = (stderr: string): null | string => {
  const lines = stderr.split("\n").map((line) => line.trim());
  const header = lines.findIndex((line) => line.includes(MISMATCH));
  if (
    header === -1 ||
    stderr.indexOf(MISMATCH) !== stderr.lastIndexOf(MISMATCH)
  )
    return null;
  const index = header + (lines[header + 1]?.startsWith("likely URL:") ? 2 : 1);
  const expected = SPECIFIED.exec(lines[index] ?? "")?.[1];
  const got = GOT.exec(lines[index + 1] ?? "")?.[1];
  if (
    expected !== FAKE_HASH ||
    got === expected ||
    !got?.startsWith("sha256-") ||
    lines.filter((line) => line.startsWith("got:")).length !== 1
  )
    return null;

  try {
    sriToHex(got);
    return got;
  } catch {
    return null;
  }
};

export function findExecutable(name: string): string {
  const pathValue = process.env["PATH"] ?? "";

  for (const directory of pathValue.split(path.delimiter)) {
    if (!directory) continue;
    const candidate = path.join(directory, name);

    try {
      fs.accessSync(candidate, fs.constants.X_OK);
      return candidate;
    } catch {
      // Try next PATH entry.
    }
  }

  throw new Error(`Required executable not found on PATH: ${name}`);
}

export function runCommand(
  executable: string,
  commandArguments: readonly string[],
  options: { check?: boolean; cwd?: string } = {},
): CommandResult {
  const result = spawnSync(executable, commandArguments, {
    cwd: options.cwd,
    encoding: "utf8",
    maxBuffer: 16 * 1024 * 1024,
  });

  if (result.error) {
    throw new Error(`Failed to spawn ${executable}: ${result.error.message}`, {
      cause: result.error,
    });
  }

  const status = result.status ?? 1;
  const output: CommandResult = {
    status,
    stderr: result.stderr,
    stdout: result.stdout,
  };

  if (status !== 0 && (options.check ?? true)) {
    throw new Error(
      `${executable} exited with ${status}:\n${tailLines(output.stderr)}`,
    );
  }

  return output;
}

export const nixpkgsPreamble = (repositoryRoot: string): string => {
  const lockPath = nixString(path.join(repositoryRoot, "flake.lock"));
  return [
    "let",
    `  lock = builtins.fromJSON (builtins.readFile ${lockPath});`,
    "  nixpkgs = lock.nodes.${lock.root}.inputs.nixpkgs;",
    "  pkgs = import (builtins.fetchTree lock.nodes.${nixpkgs}.locked) {",
    "    system = builtins.currentSystem;",
    "    config.allowUnfree = true;",
    "  };",
    "in",
    "",
  ].join("\n");
};

export function evalRaw(repositoryRoot: string, body: string): string {
  const nix = findExecutable("nix");
  const expression = nixpkgsPreamble(repositoryRoot) + body;
  const result = runCommand(
    nix,
    ["eval", "--impure", "--raw", "--expr", expression],
    { cwd: repositoryRoot },
  );
  return result.stdout.trim();
}

export function fetchGithubExpression(options: {
  hashValue: string;
  owner: string;
  repo: string;
  rev?: string;
  tag?: string;
}): string {
  const referenceLine = options.tag
    ? `tag = ${nixString(options.tag)};`
    : `rev = ${nixString(options.rev ?? "")};`;
  return [
    "pkgs.fetchFromGitHub {",
    `  owner = ${nixString(options.owner)};`,
    `  repo = ${nixString(options.repo)};`,
    `  ${referenceLine}`,
    `  hash = ${nixString(options.hashValue)};`,
    "}",
  ].join("\n");
}

export function fetchUrlExpression(options: {
  curlOptions?: readonly string[];
  fetcher?: FetcherKind;
  hashValue: string;
  name?: string;
  url: string;
}): string {
  const lines = [`pkgs.${options.fetcher ?? "fetchurl"} {`];
  if (options.name) lines.push(`  name = ${nixString(options.name)};`);
  lines.push(
    `  url = ${nixString(options.url)};`,
    `  hash = ${nixString(options.hashValue)};`,
  );

  if (options.curlOptions && options.curlOptions.length > 0) {
    const formatted = options.curlOptions
      .map((item) => nixString(item))
      .join(" ");
    lines.push(`  curlOptsList = [ ${formatted} ];`);
  }

  lines.push("}");
  return lines.join("\n");
}

export function goModulesExpression(options: {
  go: GoBuildSpec;
  repoRoot: string;
  sourceExpression: string;
  vendorHash: string;
  version: string;
}): string {
  switch (options.go.kind) {
    case "buildGoModule": {
      return [
        "(pkgs.buildGoModule {",
        `  pname = ${nixString(options.go.pname)};`,
        `  version = ${nixString(options.version)};`,
        `  src = ${options.sourceExpression};`,
        `  vendorHash = ${nixString(options.vendorHash)};`,
        "}).goModules",
      ].join("\n");
    }

    case "callPackage": {
      const packagePath = path.resolve(options.repoRoot, options.go.path);
      return [
        `((pkgs.callPackage ${nixPath(packagePath)} { }).overrideAttrs (_old: {`,
        `  version = ${nixString(options.version)};`,
        `  src = ${options.sourceExpression};`,
        `  vendorHash = ${nixString(options.vendorHash)};`,
        "})).goModules",
      ].join("\n");
    }

    case "override": {
      const attribute = validateNixAttribute(options.go.attribute);
      const lines = [
        `(pkgs.${attribute}.overrideAttrs (_old: {`,
        `  version = ${nixString(options.version)};`,
      ];
      if (options.go.clearPatches) lines.push("  patches = [ ];");
      lines.push(
        `  src = ${options.sourceExpression};`,
        `  vendorHash = ${nixString(options.vendorHash)};`,
        "})).goModules",
      );
      return lines.join("\n");
    }
  }
}

export function resolveFodHash(
  repositoryRoot: string,
  expressionForHash: (hash: string) => string,
): string {
  // A cached (name, old hash) says nothing about the current inputs.
  const probe = runCommand(
    findExecutable("nix"),
    [
      "build",
      "--impure",
      "--no-link",
      "--expr",
      nixpkgsPreamble(repositoryRoot) + expressionForHash(FAKE_HASH),
    ],
    { check: false, cwd: repositoryRoot },
  );
  const got = probe.status === 0 ? null : parseGotHash(probe.stderr);
  if (got) return got;

  throw new Error(`Failed to resolve FOD hash:\n${tailLines(probe.stderr)}`);
}

const tailLines = (text: string): string =>
  text.trim().split("\n").slice(-20).join("\n");

function validateNixAttribute(attribute: string): string {
  if (!NIX_ATTR_REGEX.test(attribute)) {
    throw new Error(`Invalid Nix attribute identifier: ${attribute}`);
  }

  return attribute;
}
