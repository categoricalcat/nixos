// Shared Effect Schema validators and JSON/file decoders for config, manifest,
// and API boundary inputs with exactOptionalPropertyTypes compatibility.

import * as Result from "effect/Result";
import * as Schema from "effect/Schema";
import * as SchemaGetter from "effect/SchemaGetter";
import { readFileSync } from "node:fs";

import { stripTrailingSlashes } from "./strings.ts";

export const WithoutTrailingSlashes = Schema.decode<Schema.String>({
  decode: SchemaGetter.transform(stripTrailingSlashes),
  encode: SchemaGetter.passthrough(),
});

export const NonEmptyString = Schema.NonEmptyString;

export const NonBlankString = Schema.String.check(
  Schema.makeFilter((value) =>
    value.trim() === "" ? "expected non-empty string" : undefined,
  ),
);

export const Port = Schema.Int.check(
  Schema.isBetween(
    { maximum: 65_535, minimum: 1 },
    { message: "expected TCP port" },
  ),
);

export const HttpUrlString = Schema.String.check(
  Schema.makeFilter((value) => {
    if (!URL.canParse(value)) return `invalid URL: ${value}`;
    const parsed = new URL(value);

    return parsed.protocol === "http:" || parsed.protocol === "https:"
      ? undefined
      : `unsupported URL scheme: ${value}`;
  }),
);

export const RecordUnknown = Schema.Record(Schema.String, Schema.Unknown);

export const StringRecord = Schema.Record(Schema.String, Schema.String);

export const decodeResult = <S extends Schema.ConstraintDecoder<unknown>>(
  schema: S,
  input: unknown,
): Result.Result<S["Type"], Schema.SchemaError> =>
  Schema.decodeUnknownResult(schema)(input);

export const decodeOrThrow = <S extends Schema.ConstraintDecoder<unknown>>(
  schema: S,
  input: unknown,
  label?: string,
): S["Type"] => {
  const decoded = Schema.decodeUnknownResult(schema)(input);
  if (Result.isSuccess(decoded)) return decoded.success;
  const detail = decoded.failure.message;
  throw new Error(label === undefined ? detail : `${label}: ${detail}`, {
    cause: decoded.failure,
  });
};

export const decodeJsonResult = <S extends Schema.ConstraintDecoder<unknown>>(
  schema: S,
  raw: string,
): Result.Result<S["Type"], Schema.SchemaError> =>
  Schema.decodeUnknownResult(Schema.fromJsonString(schema))(raw);

export const decodeJson = <S extends Schema.ConstraintDecoder<unknown>>(
  schema: S,
  raw: string,
  label?: string,
): S["Type"] => decodeOrThrow(Schema.fromJsonString(schema), raw, label);

export const decodeJsonFile = <S extends Schema.ConstraintDecoder<unknown>>(
  schema: S,
  filePath: string,
  label = filePath,
): S["Type"] => decodeJson(schema, readFileSync(filePath, "utf8"), label);

export * as Schema from "effect/Schema";
