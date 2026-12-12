// Anchored single-match Nix file rewriter and Nix lexical scanner.

import fs from "node:fs";
import path from "node:path";

import type { NixToken } from "./nix-lexer.ts";
import type { Target } from "./targets.ts";

import { nixString } from "./nix-fod.ts";
import { isFieldValue, scanNix } from "./nix-lexer.ts";

export interface BlockSpan {
  readonly block: string;
  readonly end: number;
  readonly start: number;
}

export interface TargetBlock extends BlockSpan {
  readonly filePath: string;
  readonly save: (
    newBlock: string,
    isDryRun: boolean,
    ...related: FileChange[]
  ) => boolean;
  readonly text: string;
}

interface FileChange {
  readonly after: string;
  readonly before: string;
  readonly filePath: string;
}

export function extractBlock(text: string, target: Target): BlockSpan {
  const { tokens } = scanNix(text);
  const marker = scanNix(target.startMarker).tokens;
  const index = tokens.findIndex((_, offset) =>
    isMarker(tokens, offset, marker),
  );
  const start = tokens[index]?.start;

  if (start === undefined) {
    throw new Error(
      `Target ${target.name} (${target.path}): startMarker not found`,
    );
  }

  if (
    tokens.some(
      (_, offset) => offset > index && isMarker(tokens, offset, marker),
    )
  ) {
    throw new Error(
      `Target ${target.name} (${target.path}): startMarker matched multiple times`,
    );
  }

  const end = resolveBlockEnd(tokens, index, target);
  return { block: text.slice(start, end), end, start };
}

export function loadTargetBlock(
  repositoryRoot: string,
  target: Target,
): TargetBlock {
  const filePath = path.join(repositoryRoot, target.path);
  const text = fs.readFileSync(filePath, "utf8");
  const span = extractBlock(text, target);
  return {
    ...span,
    filePath,
    save(newBlock, isDryRun, ...related) {
      const after = text.slice(0, span.start) + newBlock + text.slice(span.end);
      const files = [{ after, before: text, filePath }, ...related];
      for (const file of files) checkSnapshot(file.filePath, file.before);
      const edits = files.filter((file) => file.after !== file.before);
      if (edits.length === 0) return false;
      if (!isDryRun) replaceFiles(path.dirname(filePath), edits);
      return true;
    },
    text,
  };
}

function checkSnapshot(filePath: string, expected: string) {
  if (
    !fs.lstatSync(filePath).isFile() ||
    fs.readFileSync(filePath, "utf8") !== expected
  ) {
    throw new Error(`${filePath} changed during update; refusing to overwrite`);
  }
}

function fieldTokens(tokens: readonly NixToken[], field: string): NixToken[] {
  return tokens.filter((_, index) => isFieldValue(tokens, index, field));
}

function replaceFiles(directory: string, edits: readonly FileChange[]) {
  const scratch = fs.mkdtempSync(path.join(directory, ".update-hashes-"));
  const applied: FileChange[] = [];
  let shouldKeepBackup = false;

  try {
    for (const { after, filePath } of edits) {
      const staged = path.join(scratch, path.basename(filePath));
      fs.writeFileSync(staged, after, { flag: "wx" });
      fs.chmodSync(staged, fs.statSync(filePath).mode & 0o777);
      if (edits.length > 1) fs.copyFileSync(filePath, `${staged}.bak`);
    }

    for (const edit of edits) {
      checkSnapshot(edit.filePath, edit.before);
      fs.renameSync(
        path.join(scratch, path.basename(edit.filePath)),
        edit.filePath,
      );
      applied.push(edit);
    }
  } catch (error) {
    try {
      for (const { after, filePath } of applied.toReversed()) {
        checkSnapshot(filePath, after);
        fs.renameSync(
          path.join(scratch, `${path.basename(filePath)}.bak`),
          filePath,
        );
      }
    } catch (error_) {
      shouldKeepBackup = true;
      throw new AggregateError(
        [error, error_],
        `Rollback failed; backups in ${scratch}`,
        { cause: error_ },
      );
    }

    throw error;
  } finally {
    if (!shouldKeepBackup) fs.rmSync(scratch, { force: true, recursive: true });
  }
}

const escapes: Readonly<Record<string, string>> = { n: "\n", r: "\r", t: "\t" };

export function readAllFields(
  block: string,
  field: string,
  pairedWith?: string,
): string[] {
  const { tokens } = scanNix(block);
  const fields = fieldTokens(tokens, field);

  if (pairedWith) {
    const peers = fieldTokens(tokens, pairedWith);

    if (
      fields.length !== peers.length ||
      new Set(fields.map((token) => token.scope)).size !== fields.length ||
      fields.some((token, index) => token.scope !== peers[index]?.scope)
    ) {
      throw new Error(`Ambiguous ${field}/${pairedWith} pairing`);
    }
  }

  return fields.map((token) => stringValue(token));
}

export function readField(block: string, field: string): string {
  const values = readAllFields(block, field);

  if (values.length !== 1 || values[0] === undefined) {
    throw new Error(
      `Expected 1 '${field}' assignment in block, found ${values.length}`,
    );
  }

  return values[0];
}

export function replaceAllFields(
  block: string,
  field: string,
  values: readonly string[],
): string {
  const spans = fieldTokens(scanNix(block).tokens, field);

  if (spans.length !== values.length) {
    throw new Error(
      `Expected ${values.length} '${field}' assignments, found ${spans.length}`,
    );
  }

  let output = "";
  let cursor = 0;

  for (const [index, span] of spans.entries()) {
    const value = values[index];
    if (value === undefined) throw new Error(`Missing value for ${field}`);
    output += block.slice(cursor, span.start);
    output += value === stringValue(span) ? span.raw : nixString(value);
    cursor = span.end;
  }

  return output + block.slice(cursor);
}

function stringValue(token: NixToken): string {
  return token.raw
    .slice(1, -1)
    .replaceAll(/\\(.)/gs, (_, code: string) => escapes[code] ?? code);
}

export const replaceField = (
  block: string,
  field: string,
  newValue: string,
): string => replaceAllFields(block, field, [newValue]);

export function matchOnce(
  block: string,
  pattern: RegExp,
  label: string,
): RegExpExecArray {
  const { masked, tokens } = scanNix(block);
  const starts = new Set(tokens.map((token) => token.start));
  const flags = pattern.flags.replaceAll(/[dg]/g, "") + "dg";
  const matches = masked.matchAll(new RegExp(pattern.source, flags));
  let found: RegExpExecArray | undefined;

  for (const match of matches) {
    if (!starts.has(match.index)) continue;
    if (found) throw new Error(`Expected 1 match for ${label}, found multiple`);
    found = match;
  }

  if (!found?.indices)
    throw new Error(`Expected 1 match for ${label}, found 0`);

  // Match on masked source, but never copy masked trivia into the result.
  for (const [index, span] of found.indices.entries()) {
    if (span) found[index] = block.slice(span[0], span[1]);
  }

  return found;
}

export function replaceFields(
  block: string,
  updates: Readonly<Record<string, string>>,
): string {
  let result = block;

  for (const [field, value] of Object.entries(updates)) {
    result = replaceField(result, field, value);
  }

  return result;
}

export function replaceOnce(
  block: string,
  pattern: RegExp,
  replacer: (match: RegExpExecArray) => string,
  label: string,
): string {
  const firstMatch = matchOnce(block, pattern, label);

  return (
    block.slice(0, firstMatch.index) +
    replacer(firstMatch) +
    block.slice(firstMatch.index + firstMatch[0].length)
  );
}

export const stripNixComments = (text: string): string => scanNix(text).masked;

function findMatchingDelimiter(
  tokens: readonly NixToken[],
  openIndex: number,
  openChar: "[" | "{",
): number {
  const closeChar = openChar === "{" ? "}" : "]";
  let depth = 0;

  for (let index = openIndex; index < tokens.length; index += 1) {
    const token = tokens[index];
    if (token?.raw === openChar) depth += 1;
    if (token?.raw !== closeChar) continue;
    depth -= 1;

    if (depth === 0) {
      const next = tokens[index + 1];
      return next?.raw === ";" ? next.end : token.end;
    }
  }

  throw new Error(`Unclosed ${openChar} starting at offset ${openIndex}`);
}

function isMarker(
  tokens: readonly NixToken[],
  index: number,
  marker: readonly NixToken[],
): boolean {
  return marker.every(({ raw }, offset) => {
    const source = tokens[index + offset]?.raw;
    return raw === '"'
      ? source?.startsWith('"')
      : source === raw || (offset === 0 && source === `"${raw}"`);
  });
}

function resolveBlockEnd(
  tokens: readonly NixToken[],
  start: number,
  target: Target,
): number {
  if (!target.endMarker) {
    const braceIndex = tokens.findIndex(
      (token, index) => index >= start && token.raw === "{",
    );
    if (braceIndex === -1)
      throw new Error(`Target ${target.name}: missing '{'`);
    return findMatchingDelimiter(tokens, braceIndex, "{");
  }

  const marker = scanNix(target.endMarker).tokens;
  const markerIndex = tokens.findIndex(
    (_, index) => index >= start && isMarker(tokens, index, marker),
  );

  if (markerIndex === -1) {
    throw new Error(
      `Target ${target.name} (${target.path}): endMarker not found`,
    );
  }

  const markerEnd = markerIndex + marker.length;
  const lastCharacter = marker.at(-1)?.raw;

  if (lastCharacter === "{" || lastCharacter === "[") {
    return findMatchingDelimiter(tokens, markerEnd - 1, lastCharacter);
  }

  const semicolon = tokens.find(
    (token, index) => index >= markerEnd && token.raw === ";",
  );
  if (!semicolon)
    throw new Error(`Target ${target.name}: missing terminating ';'`);
  return semicolon.end;
}
