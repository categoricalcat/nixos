import * as Predicate from "effect/Predicate";

export const isRecord = (value: unknown): value is Record<string, unknown> =>
  Predicate.isObject(value);

export const isNonEmptyString = (value: unknown): value is string =>
  Predicate.isString(value) && value !== "";

export const isNonBlankString = (value: unknown): value is string =>
  Predicate.isString(value) && value.trim() !== "";

export const isStringArray = (value: unknown): value is string[] =>
  Array.isArray(value) && value.every((entry) => Predicate.isString(entry));

export const asRecords = (value: unknown): Record<string, unknown>[] =>
  Array.isArray(value) ? value.filter((item) => isRecord(item)) : [];

export const ownEntry = <T>(
  table: Readonly<Record<string, T>>,
  key: string,
): T | undefined => (Object.hasOwn(table, key) ? table[key] : undefined);

export const hasErrorCode = (error: unknown, code: string): boolean =>
  isRecord(error) && error["code"] === code;
