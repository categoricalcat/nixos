// Offsets refer to the original JS string, including comments and whitespace.
export interface NixToken {
  readonly end: number;
  readonly raw: string;
  readonly scope: number;
  readonly start: number;
}

export function isFieldValue(
  tokens: readonly NixToken[],
  index: number,
  field: string,
): boolean {
  const name = tokens[index - 2]?.raw;
  return (
    (name === field || name === `"${field}"`) &&
    tokens[index - 1]?.raw === "=" &&
    tokens[index]?.raw.startsWith('"') === true &&
    tokens[index + 1]?.raw === ";"
  );
}

export function scanNix(text: string) {
  const tokens: NixToken[] = [];
  const chunks: string[] = [];
  const scopes: number[] = [];
  const word = /[a-zA-Z_][a-zA-Z_0-9'-]*|\d+|\s+/y;
  let cursor = 0;
  let start = 0;

  while (start < text.length) {
    word.lastIndex = start;
    const match = word.exec(text);
    const end = match ? word.lastIndex : skipNonCode(text, start) || start + 1;
    const raw = text.slice(start, end);

    if (raw.startsWith("#") || raw.startsWith("/*")) {
      chunks.push(text.slice(cursor, start), raw.replaceAll(/[^\n]/g, " "));
      cursor = end;
    } else if (!match || raw.trim()) {
      if (raw === "}") scopes.pop();
      tokens.push({ end, raw, scope: scopes.at(-1) ?? -1, start });
      if (raw === "{") scopes.push(start);
    }

    start = end;
  }

  chunks.push(text.slice(cursor));
  return { masked: chunks.join(""), tokens };
}

function skipDoubleQuotedString(text: string, quoteIndex: number): number {
  let index = quoteIndex + 1;

  while (index < text.length) {
    if (text[index] === '"') return index + 1;
    if (text[index] === "\\") index += 2;
    else if (text.startsWith("${", index))
      index = skipInterpolation(text, index);
    else index += 1;
  }

  return text.length;
}

function skipIndentedString(text: string, startIndex: number): number {
  let index = startIndex + 2;

  while (index < text.length) {
    if (text.startsWith("${", index)) {
      index = skipInterpolation(text, index);
      continue;
    }

    if (text.startsWith("''", index)) {
      const next = text[index + 2];

      if (next === "'" || next === "$") {
        index += 3;
        continue;
      }

      if (next === "\\") {
        index += 4;
        continue;
      }

      return index + 2;
    }

    index += 1;
  }

  return text.length;
}

function skipInterpolation(text: string, startIndex: number): number {
  let depth = 1;
  let index = startIndex + 2;

  while (index < text.length && depth > 0) {
    const skipped = skipNonCode(text, index);

    if (skipped) {
      index = skipped;
      continue;
    }

    if (text[index] === "{") depth += 1;
    else if (text[index] === "}") depth -= 1;
    index += 1;
  }

  return index;
}

function skipNonCode(text: string, index: number): number {
  if (text[index] === '"') return skipDoubleQuotedString(text, index);
  if (text.startsWith("''", index)) return skipIndentedString(text, index);

  if (text[index] === "#") {
    const newline = text.indexOf("\n", index);
    return newline === -1 ? text.length : newline;
  }

  if (text.startsWith("/*", index)) {
    const close = text.indexOf("*/", index + 2);
    return close === -1 ? text.length : close + 2;
  }

  return 0;
}
