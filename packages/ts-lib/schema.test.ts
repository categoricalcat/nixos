/* eslint-disable sonarjs/no-clear-text-protocols -- HTTP/FTP fixture URLs for testing URL scheme rejection */

import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import path from "node:path";
import { describe, it } from "node:test";

import { Result } from "./outcome.ts";
import {
  decodeJson,
  decodeJsonFile,
  decodeJsonResult,
  decodeOrThrow,
  decodeResult,
  HttpUrlString,
  NonBlankString,
  Port,
  RecordUnknown,
  Schema,
  StringRecord,
} from "./schema.ts";
import { withWorkdir } from "./test-support.ts";

const SampleConfig = Schema.Struct({
  host: NonBlankString,
  port: Port,
  tags: Schema.optionalKey(StringRecord),
  url: Schema.optionalKey(HttpUrlString),
});

describe("schema validators and JSON decoders", () => {
  it("enforces exactOptionalPropertyTypes with Schema.optionalKey", () => {
    const minimal = decodeOrThrow(SampleConfig, {
      host: "localhost",
      port: 80,
    });

    assert.deepEqual(minimal, { host: "localhost", port: 80 });
    assert.equal(Object.hasOwn(minimal, "tags"), false);
    assert.equal(Object.hasOwn(minimal, "url"), false);

    const explicitUndefined = decodeResult(SampleConfig, {
      host: "localhost",
      port: 80,
      tags: undefined,
    });

    assert.equal(Result.isFailure(explicitUndefined), true);
  });

  it("validates NonBlankString, Port, HttpUrlString, and RecordUnknown", () => {
    assert.equal(Result.isSuccess(decodeResult(NonBlankString, " x ")), true);

    for (const blank of ["", " ".repeat(3), "\t\n"]) {
      assert.equal(Result.isFailure(decodeResult(NonBlankString, blank)), true);
    }

    assert.equal(decodeOrThrow(Port, 1), 1);
    assert.equal(decodeOrThrow(Port, 65_535), 65_535);

    for (const badPort of [0, -1, 65_536, 1.5, NaN, "80"]) {
      assert.equal(Result.isFailure(decodeResult(Port, badPort)), true);
    }

    assert.equal(
      decodeOrThrow(HttpUrlString, "http://127.0.0.1:8080/api"),
      "http://127.0.0.1:8080/api",
    );
    assert.equal(
      decodeOrThrow(HttpUrlString, "https://example.invalid"),
      "https://example.invalid",
    );

    for (const badUrl of [
      "ftp://example.invalid",
      "file:///etc/passwd",
      "not-a-url",
      "",
    ]) {
      assert.equal(Result.isFailure(decodeResult(HttpUrlString, badUrl)), true);
    }

    assert.deepEqual(decodeOrThrow(RecordUnknown, { a: 1, b: [true] }), {
      a: 1,
      b: [true],
    });
    assert.equal(Result.isFailure(decodeResult(RecordUnknown, [1, 2])), true);
  });

  it("decodes JSON strings and files without throw leaks and preserves label/cause", () => {
    assert.deepEqual(
      decodeJson(SampleConfig, '{"host":"127.0.0.1","port":24080}'),
      { host: "127.0.0.1", port: 24_080 },
    );

    assert.equal(
      Result.isFailure(decodeJsonResult(SampleConfig, "{broken")),
      true,
    );

    assert.throws(
      () => decodeJson(SampleConfig, '{"host":"","port":80}', "targets.json"),
      /targets\.json:/,
    );

    withWorkdir("ts-lib-schema-", (directory) => {
      const filePath = path.join(directory, "config.json");

      writeFileSync(
        filePath,
        JSON.stringify({
          host: "nas",
          port: 443,
          tags: { env: "prod" },
          url: "https://nas.example.invalid",
        }),
        "utf8",
      );

      assert.deepEqual(decodeJsonFile(SampleConfig, filePath), {
        host: "nas",
        port: 443,
        tags: { env: "prod" },
        url: "https://nas.example.invalid",
      });
    });
  });
});
