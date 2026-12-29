import assert from "node:assert/strict";
import { test } from "node:test";

import { mulberry32, shuffle } from "../ts-lib/test-support.ts";
import { evidence, preferences, resource } from "./mime.ts";

test("preferences are normalized and evidence is never verified from URLs", () => {
  assert.deepEqual(
    preferences([" Audio/* ", "audio/*", "application/vnd.x+json"]),
    ["application/vnd.x+json", "audio/*"],
  );

  for (const bad of [
    [],
    ["*/pdf"],
    ["application/*+json"],
    ["text/plain;charset=utf8"],
    Array.from({ length: 33 }, () => "*/*"),
  ]) {
    assert.throws(() => preferences(bad));
  }

  const hint = evidence(
    { mime_type: "text/html", url: "https://example.org/x.pdf" },
    ["application/pdf"],
  );

  assert.equal(hint.matches, false);
  assert.equal(hint.verified, false);
  assert.equal(evidence({}, ["*/*"]).matches, false);
});

test("typed Firecrawl conversions return provenance or fail on empty, unsupported and HTML-option requests", () => {
  const metadata = { contentType: "application/pdf" };
  assert.throws(
    () => resource({ metadata }, "https://example.org", false),
    /empty_extraction/,
  );
  assert.throws(
    () =>
      resource(
        { metadata: { contentType: "application/x-unknown" } },
        "x",
        false,
      ),
    /unsupported_mime/,
  );
  assert.equal(
    resource(
      { metadata: { contentType: "text/html; charset=utf-8" } },
      "x",
      false,
    ),
    null,
  );
  assert.throws(
    () =>
      resource(
        { markdown: "a,b", metadata: { contentType: "text/csv" } },
        "x",
        true,
      ),
    /omit_html_options/,
  );

  const csv = resource(
    { markdown: "a,b", metadata: { contentType: "text/csv" } },
    "x",
    false,
  );

  assert.equal(
    (JSON.parse(csv ?? "") as { processor: string }).processor,
    "structured",
  );
});

const SEED = 0x20_26_12_28;
const CASES = 200;

const POOL = [
  "*/*",
  "application/pdf",
  "application/vnd.x+json",
  "audio/*",
  "image/svg+xml",
  "text/csv",
];

test("property: mimeTypes normalization is idempotent and ignores order, case, padding and repeats", () => {
  const random = mulberry32(SEED);

  for (let index = 0; index < CASES; index += 1) {
    const picked = shuffle(POOL, random).slice(
      0,
      1 + Math.floor(random() * POOL.length),
    );

    const noisy = shuffle([...picked, picked[0] ?? "*/*"], random).map(
      (type) => {
        const cased = random() < 0.5 ? type.toUpperCase() : type;
        return random() < 0.5 ? ` ${cased}\t` : cased;
      },
    );

    const normalized = preferences(picked);
    const label = `case ${index} (seed ${SEED})`;
    assert.deepEqual(preferences(noisy), normalized, label);
    assert.deepEqual(preferences(normalized), normalized, label);
  }
});
