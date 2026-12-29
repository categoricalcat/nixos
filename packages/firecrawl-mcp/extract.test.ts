import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { test } from "node:test";

import { archive, textDocument } from "./archive.ts";
import { audioFormat, document, pdf, transcript } from "./extract.ts";

const { zipSync }: { zipSync(files: Record<string, Uint8Array>): Uint8Array } =
  createRequire(import.meta.url)("fflate");

test("structured text keeps data and enclosure URLs intact", () => {
  for (const text of [
    "a,b\n1,2",
    "a\tb",
    '{"n":1}',
    "<rss><enclosure url='x'/></rss>",
  ]) {
    assert.deepEqual(textDocument(Buffer.from(text)), {
      content: text,
      processor: "utf8",
    });
  }

  for (const text of ["\0", "<!DOCTYPE a><a/>", "<!ENTITY a 'x'><a/>", "<a>"]) {
    assert.throws(() => textDocument(Buffer.from(text)));
  }

  assert.throws(
    () =>
      document(Buffer.from("plain"), { kind: "text", page: 1, pdfOnly: true }),
    /page_requires_pdf/,
  );
});

test("office files preserve paragraphs and cell references and reject macros", () => {
  const types = { "[Content_Types].xml": Buffer.from("<Types/>") };

  const word = {
    ...types,
    "word/document.xml": Buffer.from("<doc><p>Hello</p></doc>"),
  };

  assert.deepEqual(archive(zipSync(word)), {
    content: [["word/document.xml", ["Hello"]]],
    processor: "docx",
  });
  assert.throws(
    () =>
      archive(zipSync({ ...word, "word/vbaProject.bin": Buffer.from("x") })),
    /macros/,
  );
  const sheet = "xl/worksheets/sheet1.xml";

  const book = zipSync({
    ...types,
    [sheet]: Buffer.from(
      '<worksheet><row><c r="B1" t="s"><v>0</v></c></row></worksheet>',
    ),
    "xl/sharedStrings.xml": Buffer.from("<sst><si><t>Hi</t></si></sst>"),
  });

  assert.deepEqual(archive(book), {
    content: [[sheet, [[["B1", "Hi"]]]]],
    processor: "xlsx",
  });
});

test("only blank PDF pages require OCR", () => {
  const calls: string[] = [];
  const answers = ["Pages: 2", "first", "", "", "scan"];

  const result = pdf(1, (tool) => {
    calls.push(tool);
    return answers.shift() ?? "";
  });

  assert.deepEqual(result.content.pages, [
    { mode: "text", page: 1, text: "first" },
    { mode: "ocr", page: 2, text: "scan" },
  ]);
  assert.deepEqual(calls, [
    "pdfinfo",
    "pdftotext",
    "pdftotext",
    "pdftoppm",
    "tesseract",
  ]);
  assert.throws(() => pdf(3, () => "Pages: 2"), /invalid_page/);
});

test("media requires audio and timestamps include the source offset", () => {
  assert.throws(() => audioFormat('{"streams":[]}'), /no_audio/);

  const raw = JSON.stringify({
    transcription: [{ offsets: { from: 100, to: 300 }, text: "Hi" }],
  });

  assert.deepEqual(transcript(raw, 10), [
    { endMs: 10_300, startMs: 10_100, text: "Hi" },
  ]);
});
