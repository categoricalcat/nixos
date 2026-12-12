// Active hash scanner and disjoint-partition coverage checker across *.nix.

import fs from "node:fs";
import path from "node:path";

import type { Target } from "./targets.ts";

import { isFieldValue, scanNix } from "./nix-lexer.ts";
import { extractBlock } from "./rewrite.ts";
import { TARGETS } from "./targets.ts";

const SRI_HASH_REGEX = /^sha(?:256|512)-[A-Za-z0-9+/]{40,}={0,2}$/;
const HEX_SHA256_REGEX = /^[0-9a-fA-F]{64}$/;
const IGNORED_DIRECTORIES = new Set([".direnv", ".git", "node_modules"]);

interface NamedSpan {
  readonly end: number;
  readonly name: string;
  readonly start: number;
}

const compareStrings = (left: string, right: string): number =>
  left.localeCompare(right);

export function checkCoverage(
  repositoryRoot: string,
  targets: readonly Target[] = TARGETS,
): string[] {
  const fileCache = new Map<string, string>();
  const { expected, issues, spansByFile } = validateTargets(
    repositoryRoot,
    targets,
    fileCache,
  );
  return [
    ...issues,
    ...findOverlappingSpans(spansByFile),
    ...findFileCountMismatches(repositoryRoot, expected, fileCache),
  ];
}

export function scanActiveHashes(
  text: string,
): readonly { readonly hash: string; readonly line: number }[] {
  const found: { hash: string; line: number }[] = [];
  const { tokens } = scanNix(text);
  let cursor = 0;
  let line = 1;

  for (const [index, token] of tokens.entries()) {
    if (!token.raw.startsWith('"')) continue;
    const hash = token.raw.slice(1, -1);
    if (
      !SRI_HASH_REGEX.test(hash) &&
      !(HEX_SHA256_REGEX.test(hash) && isFieldValue(tokens, index, "sha256"))
    )
      continue;
    line += text.slice(cursor, token.start).split("\n").length - 1;
    cursor = token.start;
    found.push({ hash, line });
  }

  return found;
}

function collectNixFiles(directory: string, relativePrefix = ""): string[] {
  const results: string[] = [];
  const entries = fs.readdirSync(directory, { withFileTypes: true });

  for (const entry of entries) {
    if (IGNORED_DIRECTORIES.has(entry.name)) continue;

    const relative = relativePrefix
      ? `${relativePrefix}/${entry.name}`
      : entry.name;
    const fullPath = path.join(directory, entry.name);

    if (entry.isDirectory()) {
      results.push(...collectNixFiles(fullPath, relative));
    } else if (entry.isFile() && entry.name.endsWith(".nix")) {
      results.push(relative);
    }
  }

  return results.toSorted(compareStrings);
}

function findFileCountMismatches(
  repositoryRoot: string,
  expected: ReadonlyMap<string, number>,
  fileCache: ReadonlyMap<string, string>,
): string[] {
  const issues: string[] = [];
  const actual = new Map<
    string,
    readonly { readonly hash: string; readonly line: number }[]
  >();

  for (const relative of collectNixFiles(repositoryRoot)) {
    const text =
      fileCache.get(relative) ??
      fs.readFileSync(path.join(repositoryRoot, relative), "utf8");
    const hashes = scanActiveHashes(text);
    if (hashes.length > 0) actual.set(relative, hashes);
  }

  const allPaths = [
    ...new Set([...actual.keys(), ...expected.keys()]),
  ].toSorted(compareStrings);

  for (const relative of allPaths) {
    const found = actual.get(relative) ?? [];
    const want = expected.get(relative) ?? 0;
    if (found.length === want) continue;
    const lines = found.map((item) => `L${item.line}`).join(", ") || "none";
    issues.push(
      `${relative}: expected ${want} registered hash(es), found ${found.length} (${lines})`,
    );
  }

  return issues;
}

function findOverlappingSpans(
  spansByFile: ReadonlyMap<string, readonly NamedSpan[]>,
): string[] {
  const issues: string[] = [];

  for (const [relativePath, spans] of spansByFile) {
    const sorted = spans.toSorted((left, right) => left.start - right.start);

    for (let index = 1; index < sorted.length; index += 1) {
      const previous = sorted[index - 1];
      const current = sorted[index];

      if (previous && current && current.start < previous.end) {
        issues.push(
          `${relativePath}: overlapping target spans '${previous.name}' and '${current.name}'`,
        );
      }
    }
  }

  return issues;
}

function readCachedFile(
  repositoryRoot: string,
  relativePath: string,
  fileCache: Map<string, string>,
): null | string {
  const cached = fileCache.get(relativePath);
  if (cached !== undefined) return cached;
  const fullPath = path.join(repositoryRoot, relativePath);
  if (!fs.existsSync(fullPath)) return null;
  const text = fs.readFileSync(fullPath, "utf8");
  fileCache.set(relativePath, text);
  return text;
}

function validateTargets(
  repositoryRoot: string,
  targets: readonly Target[],
  fileCache: Map<string, string>,
): {
  readonly expected: Map<string, number>;
  readonly issues: string[];
  readonly spansByFile: Map<string, NamedSpan[]>;
} {
  const issues: string[] = [];
  const expected = new Map<string, number>();
  const spansByFile = new Map<string, NamedSpan[]>();
  const seenNames = new Set<string>();

  for (const target of targets) {
    if (seenNames.has(target.name)) {
      issues.push(`Duplicate target name: ${target.name}`);
    } else {
      seenNames.add(target.name);
    }

    expected.set(
      target.path,
      (expected.get(target.path) ?? 0) + target.hashCount,
    );
    const text = readCachedFile(repositoryRoot, target.path, fileCache);

    if (text === null) {
      issues.push(`Registered file missing: ${target.path} (${target.name})`);
      continue;
    }

    try {
      const span = extractBlock(text, target);
      const blockHashes = scanActiveHashes(span.block);

      if (blockHashes.length !== target.hashCount) {
        issues.push(
          `${target.path} (${target.name}): expected ${target.hashCount} hash(es) in block, found ${blockHashes.length}`,
        );
      }

      const fileSpans = spansByFile.get(target.path) ?? [];
      fileSpans.push({ end: span.end, name: target.name, start: span.start });
      spansByFile.set(target.path, fileSpans);
    } catch (error) {
      issues.push(error instanceof Error ? error.message : String(error));
    }
  }

  return { expected, issues, spansByFile };
}
