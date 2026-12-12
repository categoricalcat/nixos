// Pure version comparison, npm semver range solver, and PyPI wheel selector.

import { hexToSri } from "./nix-fod.ts";

const DIGITS_REGEX = /\d+/g;
const PRERELEASE_REGEX = /(?:alpha|beta|rc|pre|dev|(?:\d|\.)[abc]\d)/i;
const SEMVER_REGEX = /^(\d+)\.(\d+)\.(\d+)$/;
const PARTIAL_SEMVER_REGEX = /^(\d+)(?:\.(\d+))?(?:\.(\d+))?$/;
const CPYTHON_TAG_REGEX = /^cp3(\d+)$/;

export interface PypiReleaseFile {
  readonly digests?: { readonly sha256?: string };
  readonly filename?: string;
  readonly packagetype?: string;
  readonly url?: string;
  readonly yanked?: boolean;
}

export type SemverTuple = readonly [number, number, number];

interface PartialSemver {
  readonly depth: 1 | 2 | 3;
  readonly tuple: SemverTuple;
}

const SEMVER_OPERATORS: readonly (readonly [
  string,
  (version: SemverTuple, parsed: PartialSemver) => boolean,
])[] = [
  [">=", (version, parsed) => compareSemver(version, parsed.tuple) >= 0],
  [
    "<=",
    (version, parsed) =>
      parsed.depth === 3
        ? compareSemver(version, parsed.tuple) <= 0
        : compareSemver(version, bumpAtDepth(parsed.tuple, parsed.depth)) < 0,
  ],
  [
    ">",
    (version, parsed) =>
      parsed.depth === 3
        ? compareSemver(version, parsed.tuple) > 0
        : compareSemver(version, bumpAtDepth(parsed.tuple, parsed.depth)) >= 0,
  ],
  ["<", (version, parsed) => compareSemver(version, parsed.tuple) < 0],
];

export const isPrerelease = (version: string): boolean =>
  PRERELEASE_REGEX.test(version);

export function compareVersionParts(left: string, right: string): number {
  const leftParts = (left.match(DIGITS_REGEX) ?? []).map(Number);
  const rightParts = (right.match(DIGITS_REGEX) ?? []).map(Number);
  const length = Math.max(leftParts.length, rightParts.length);

  for (let index = 0; index < length; index += 1) {
    const a = leftParts[index] ?? 0;
    const b = rightParts[index] ?? 0;
    if (a !== b) return a - b;
  }

  return 0;
}

export function isMatchingWheel(filename: string, abiTag: string): boolean {
  if (!filename.endsWith(".whl")) return false;
  const segments = filename.slice(0, -4).split("-");
  if (segments.length < 5) return false;

  const pythonTag = segments.at(-3) ?? "";
  const abiField = segments.at(-2) ?? "";
  const platformTag = segments.at(-1) ?? "";

  if (abiField === "none" && platformTag === "any") {
    return pythonTag.split(".").some((tag) => tag === "py3" || tag === abiTag);
  }

  const hasLinuxX64 = platformTag
    .split(".")
    .some((tag) => tag.startsWith("manylinux") && tag.endsWith("_x86_64"));
  if (!hasLinuxX64) return false;
  if (abiField === abiTag) return true;
  return abiField === "abi3" && isCompatibleAbi3Python(pythonTag, abiTag);
}

export function parseSemver(version: string): null | SemverTuple {
  const match = SEMVER_REGEX.exec(version);
  return match ? [Number(match[1]), Number(match[2]), Number(match[3])] : null;
}

export function resolveSemverRange(
  versions: readonly string[],
  spec: string,
): string {
  const branches = spec
    .split("||")
    .map((branch) => branch.trim().split(/\s+/).filter(Boolean))
    .filter((tokens) => tokens.length > 0);

  if (branches.length === 0) {
    throw new Error(`Empty npm semver range: ${spec}`);
  }

  const matching = versions
    .map((version) => ({ semver: parseSemver(version), version }))
    .filter(
      (entry): entry is { semver: SemverTuple; version: string } =>
        entry.semver !== null,
    )
    .filter((entry) =>
      branches.some((tokens) =>
        tokens.every((token) => isSatisfyingToken(entry.semver, token)),
      ),
    )
    .toSorted((left, right) => compareSemver(left.semver, right.semver));

  const best = matching.at(-1);
  if (!best) throw new Error(`No version matched npm range ${spec}`);
  return best.version;
}

export function selectPypiWheel(
  releases: Readonly<Record<string, readonly PypiReleaseFile[]>>,
  abiTag: string,
  options: { allowPrerelease?: boolean; allowYanked?: boolean } = {},
): { readonly sri: string; readonly url: string; readonly version: string } {
  const candidateVersions = Object.keys(releases)
    .filter((version) => options.allowPrerelease || !isPrerelease(version))
    .toSorted(compareVersionParts)
    .toReversed();

  for (const version of candidateVersions) {
    const files = releases[version] ?? [];

    for (const item of files) {
      if (
        item.packagetype !== "bdist_wheel" ||
        (!options.allowYanked && item.yanked === true) ||
        !isMatchingWheel(item.filename ?? "", abiTag)
      ) {
        continue;
      }

      const sha256 = item.digests?.sha256;
      const url = item.url;

      if (!sha256 || !url) {
        throw new TypeError(
          `Incomplete wheel metadata for ${item.filename ?? version}`,
        );
      }

      return { sri: hexToSri(sha256), url, version };
    }
  }

  throw new Error(`No compatible ${abiTag} manylinux x86_64 wheel found`);
}

const compareSemver = (left: SemverTuple, right: SemverTuple): number => {
  if (left[0] !== right[0]) return left[0] - right[0];
  if (left[1] !== right[1]) return left[1] - right[1];
  return left[2] - right[2];
};

function bumpAtDepth(tuple: SemverTuple, depth: 1 | 2): SemverTuple {
  return depth === 1 ? [tuple[0] + 1, 0, 0] : [tuple[0], tuple[1] + 1, 0];
}

function caretUpperBound(parsed: PartialSemver): SemverTuple {
  const [major, minor, patch] = parsed.tuple;
  if (parsed.depth === 1 || major > 0) return [major + 1, 0, 0];
  if (parsed.depth === 2 || minor > 0) return [0, minor + 1, 0];
  return [0, 0, patch + 1];
}

function isCompatibleAbi3Python(pythonTag: string, abiTag: string): boolean {
  const targetMatch = CPYTHON_TAG_REGEX.exec(abiTag);
  const targetMinor = targetMatch ? Number(targetMatch[1]) : NaN;

  return pythonTag.split(".").some((tag) => {
    if (tag === "py3") return true;
    const tagMatch = CPYTHON_TAG_REGEX.exec(tag);
    return (
      tagMatch !== null &&
      !Number.isNaN(targetMinor) &&
      Number(tagMatch[1]) <= targetMinor
    );
  });
}

const WILDCARD_TOKENS = new Set(["*", "X", "x"]);

function isCaretMatch(version: SemverTuple, raw: string): boolean {
  const parsed = parsePartialSemver(raw);
  return (
    parsed !== null &&
    compareSemver(version, parsed.tuple) >= 0 &&
    compareSemver(version, caretUpperBound(parsed)) < 0
  );
}

function isExactOrPartialMatch(version: SemverTuple, raw: string): boolean {
  const parsed = parsePartialSemver(raw);
  if (parsed === null) return false;
  if (parsed.depth === 3) return compareSemver(version, parsed.tuple) === 0;
  return (
    compareSemver(version, parsed.tuple) >= 0 &&
    compareSemver(version, bumpAtDepth(parsed.tuple, parsed.depth)) < 0
  );
}

function isSatisfyingToken(version: SemverTuple, token: string): boolean {
  if (WILDCARD_TOKENS.has(token)) return true;
  if (token.startsWith("~")) return isTildeMatch(version, token.slice(1));
  if (token.startsWith("^")) return isCaretMatch(version, token.slice(1));

  for (const [operator, predicate] of SEMVER_OPERATORS) {
    if (!token.startsWith(operator)) continue;
    const parsed = parsePartialSemver(token.slice(operator.length));
    return parsed !== null && predicate(version, parsed);
  }

  return isExactOrPartialMatch(version, token.replace(/^=/, ""));
}

function isTildeMatch(version: SemverTuple, raw: string): boolean {
  const parsed = parsePartialSemver(raw);
  if (parsed === null) return false;
  const upper = bumpAtDepth(parsed.tuple, parsed.depth === 1 ? 1 : 2);
  return (
    compareSemver(version, parsed.tuple) >= 0 &&
    compareSemver(version, upper) < 0
  );
}

function parsePartialSemver(raw: string): null | PartialSemver {
  const trimmed = raw.replace(/(?:\.[*xX])+$/, "");
  const match = PARTIAL_SEMVER_REGEX.exec(trimmed);
  if (!match) return null;

  const major = Number(match[1]);
  const minor = match[2] === undefined ? 0 : Number(match[2]);
  const patch = match[3] === undefined ? 0 : Number(match[3]);
  let depth: 1 | 2 | 3 = 1;
  if (match[3] !== undefined) depth = 3;
  else if (match[2] !== undefined) depth = 2;
  return { depth, tuple: [major, minor, patch] };
}
