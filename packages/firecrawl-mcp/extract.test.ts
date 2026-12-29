import assert from "node:assert/strict";
import {
  chmodSync,
  mkdirSync,
  mkdtempSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { createRequire } from "node:module";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { crc32, deflateSync } from "node:zlib";

import { withCleanup } from "../ts-lib/outcome.ts";
import { archive, textDocument } from "./archive.ts";
import {
  assertPixelBudget,
  audioFormat,
  document,
  imageDimensions,
  media,
  pdf,
  transcript,
} from "./extract.ts";

const { zipSync }: { zipSync(files: Record<string, Uint8Array>): Uint8Array } =
  createRequire(import.meta.url)("fflate");

function buildMinimalPdf() {
  const objects = [
    "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
    "2 0 obj\n<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>\nendobj\n",
    "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 5 0 R /Resources << /Font << /F1 6 0 R >> >> >>\nendobj\n",
    "4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 64 64] >>\nendobj\n",
    "5 0 obj\n<< /Length 44 >>\nstream\nBT /F1 18 Tf 20 100 Td (Hello PDF) Tj ET\nendstream\nendobj\n",
    "6 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n",
  ];

  let body = "%PDF-1.4\n";
  const offsets = [0];

  for (const object of objects) {
    offsets.push(Buffer.byteLength(body, "latin1"));
    body += object;
  }

  const xrefStart = Buffer.byteLength(body, "latin1");
  body += `xref\n0 ${offsets.length}\n0000000000 65535 f \n`;

  for (let index = 1; index < offsets.length; index++) {
    body += `${String(offsets[index]).padStart(10, "0")} 00000 n \n`;
  }

  body += `trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n${xrefStart}\n%%EOF\n`;
  return Buffer.from(body, "latin1");
}

function buildPng(width: number, height: number): Buffer {
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8;
  ihdr[9] = 0;

  const raw = Buffer.alloc(height * (1 + width), 0xff);

  for (let row = 0; row < height; row++) {
    raw[row * (1 + width)] = 0;
  }

  return Buffer.concat([
    Buffer.from("89504e470d0a1a0a", "hex"),
    pngChunk("IHDR", ihdr),
    pngChunk("IDAT", deflateSync(raw)),
    pngChunk("IEND", Buffer.alloc(0)),
  ]);
}

function buildWav(seconds: number): Buffer {
  const sampleRate = 16_000;
  const samples = sampleRate * seconds;
  const dataBytes = samples * 2;
  const buffer = Buffer.alloc(44 + dataBytes);
  buffer.write("RIFF", 0, "ascii");
  buffer.writeUInt32LE(36 + dataBytes, 4);
  buffer.write("WAVEfmt ", 8, "ascii");
  buffer.writeUInt32LE(16, 16);
  buffer.writeUInt16LE(1, 20);
  buffer.writeUInt16LE(1, 22);
  buffer.writeUInt32LE(sampleRate, 24);
  buffer.writeUInt32LE(sampleRate * 2, 28);
  buffer.writeUInt16LE(2, 32);
  buffer.writeUInt16LE(16, 34);
  buffer.write("data", 36, "ascii");
  buffer.writeUInt32LE(dataBytes, 40);

  for (let index = 0; index < samples; index++) {
    const sample = Math.round(
      12_000 * Math.sin((2 * Math.PI * 440 * index) / sampleRate),
    );

    buffer.writeInt16LE(sample, 44 + index * 2);
  }

  return buffer;
}

function jpegSofHeader(width: number, height: number): Buffer {
  const buffer = Buffer.alloc(13);
  buffer[0] = 0xff;
  buffer[1] = 0xd8;
  buffer[2] = 0xff;
  buffer[3] = 0xc0;
  buffer.writeUInt16BE(9, 4);
  buffer[6] = 8;
  buffer.writeUInt16BE(height, 7);
  buffer.writeUInt16BE(width, 9);
  buffer[11] = 3;
  buffer[12] = 1;
  return buffer;
}

function pngChunk(type: string, data: Buffer): Buffer {
  const body = Buffer.concat([Buffer.from(type, "ascii"), data]);
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length, 0);
  const tail = Buffer.alloc(4);
  tail.writeUInt32BE(crc32(body) >>> 0, 0);
  return Buffer.concat([length, body, tail]);
}

function pngHeader(width: number, height: number): Buffer {
  const buffer = Buffer.alloc(24);
  Buffer.from("89504e470d0a1a0a0000000d49484452", "hex").copy(buffer, 0);
  buffer.writeUInt32BE(width, 16);
  buffer.writeUInt32BE(height, 20);
  return buffer;
}

function setEnvironment(name: string, value: string | undefined) {
  if (value === undefined) delete process.env[name];
  else process.env[name] = value;
}

function tiffHeader(width: number, height: number, isLittle: boolean): Buffer {
  const buffer = Buffer.alloc(34);
  buffer.write(isLittle ? "49492a00" : "4d4d002a", 0, "hex");
  const view = new DataView(buffer.buffer);
  view.setUint32(4, 8, isLittle);
  view.setUint16(8, 2, isLittle);
  view.setUint16(10, 256, isLittle);
  view.setUint16(12, 4, isLittle);
  view.setUint32(14, 1, isLittle);
  view.setUint32(18, width, isLittle);
  view.setUint16(22, 257, isLittle);
  view.setUint16(24, 4, isLittle);
  view.setUint32(26, 1, isLittle);
  view.setUint32(30, height, isLittle);
  return buffer;
}

function webpVp8xHeader(width: number, height: number): Buffer {
  const buffer = Buffer.alloc(30);
  buffer.write("RIFF", 0, "ascii");
  buffer.write("WEBPVP8X", 8, "ascii");
  const w = width - 1;
  const h = height - 1;
  buffer[24] = w & 0xff;
  buffer[25] = (w >> 8) & 0xff;
  buffer[26] = (w >> 16) & 0xff;
  buffer[27] = h & 0xff;
  buffer[28] = (h >> 8) & 0xff;
  buffer[29] = (h >> 16) & 0xff;
  return buffer;
}

async function withWorkdirCwd<T>(
  action: (directory: string) => Promise<T> | T,
): Promise<T> {
  const originalCwd = process.cwd();
  const base = process.env["TMPDIR"] ?? os.tmpdir();
  const directory = mkdtempSync(path.join(base, "extract-test-"));

  return await withCleanup(
    async () => {
      process.chdir(directory);
      return await action(directory);
    },
    () => {
      process.chdir(originalCwd);
      rmSync(directory, { force: true, recursive: true });
    },
  );
}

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

test("archive parses OpenDocument, EPUB, and PPTX containers", () => {
  const odt = zipSync({
    "content.xml": Buffer.from("<text:p>Hello ODT</text:p>"),
    mimetype: Buffer.from("application/vnd.oasis.opendocument.text"),
  });

  assert.deepEqual(archive(odt), {
    content: [["content", "Hello ODT"]],
    processor: "application/vnd.oasis.opendocument.text",
  });

  const ods = zipSync({
    "content.xml": Buffer.from("<table:table-cell>42</table:table-cell>"),
    mimetype: Buffer.from("application/vnd.oasis.opendocument.spreadsheet"),
  });

  assert.deepEqual(archive(ods), {
    content: [["content", "42"]],
    processor: "application/vnd.oasis.opendocument.spreadsheet",
  });

  const odp = zipSync({
    "content.xml": Buffer.from("<draw:text-box>Deck</draw:text-box>"),
    mimetype: Buffer.from("application/vnd.oasis.opendocument.presentation"),
  });

  assert.deepEqual(archive(odp), {
    content: [["content", "Deck"]],
    processor: "application/vnd.oasis.opendocument.presentation",
  });

  const epub = zipSync({
    "META-INF/container.xml": Buffer.from(
      '<container><rootfiles><rootfile full-path="OEBPS/book.opf"/></rootfiles></container>',
    ),
    mimetype: Buffer.from("application/epub+zip"),
    "OEBPS/book.opf": Buffer.from(
      '<package><manifest><item href="ch1.xhtml" id="c1"/></manifest><spine><itemref idref="c1"/></spine></package>',
    ),
    "OEBPS/ch1.xhtml": Buffer.from(
      "<html><body><p>Chapter 1</p></body></html>",
    ),
  });

  assert.deepEqual(archive(epub), {
    content: [["OEBPS/ch1.xhtml", "Chapter 1"]],
    processor: "epub",
  });

  const pptx = zipSync({
    "[Content_Types].xml": Buffer.from("<Types/>"),
    "ppt/slides/slide1.xml": Buffer.from("<p:sld><a:p>Slide One</a:p></p:sld>"),
  });

  assert.deepEqual(archive(pptx), {
    content: [["ppt/slides/slide1.xml", ["Slide One"]]],
    processor: "pptx",
  });
});

test("image pixel budgets guard PNG, JPEG, WebP, TIFF, and rendered PDF pages", () => {
  assert.deepEqual(imageDimensions(pngHeader(320, 240)), {
    height: 240,
    width: 320,
  });
  assert.deepEqual(imageDimensions(jpegSofHeader(800, 600)), {
    height: 600,
    width: 800,
  });
  assert.deepEqual(imageDimensions(webpVp8xHeader(1024, 768)), {
    height: 768,
    width: 1024,
  });
  assert.deepEqual(imageDimensions(tiffHeader(640, 480, true)), {
    height: 480,
    width: 640,
  });
  assert.deepEqual(imageDimensions(tiffHeader(640, 480, false)), {
    height: 480,
    width: 640,
  });

  for (const oversized of [
    pngHeader(20_000, 1),
    pngHeader(10_000, 5000),
    jpegSofHeader(8000, 6000),
    webpVp8xHeader(20_000, 100),
    tiffHeader(10_000, 5000, true),
  ]) {
    assert.throws(
      () => assertPixelBudget(imageDimensions(oversized)),
      /image_pixel_limit/,
    );
    assert.throws(
      () => document(oversized, { kind: "document", page: 1 }),
      /image_pixel_limit/,
    );
  }

  assert.throws(
    () =>
      pdf(
        1,
        (tool) => (tool === "pdfinfo" ? "Pages: 1" : ""),
        () => {
          assertPixelBudget({ height: 20_000, width: 100 });
        },
      ),
    /image_pixel_limit/,
  );
});

test("real extractor processors run RTF, PNG OCR, PDF, and ffmpeg/ffprobe audio windows", async () => {
  await withWorkdirCwd(async (directory) => {
    const rtf = Buffer.from(String.raw`{\rtf1\ansi Hello RTF}`);
    writeFileSync("source", rtf);

    const rtfResult = document(rtf, { kind: "document", page: 1 }) as {
      content: string;
      processor: string;
    };

    assert.equal(rtfResult.processor, "rtf");
    assert.match(rtfResult.content, /Hello RTF/);

    rmSync("source", { force: true });
    const png = buildPng(64, 32);
    writeFileSync("source", png);

    const ocrResult = document(png, { kind: "document", page: 1 }) as {
      processor: string;
    };

    assert.equal(ocrResult.processor, "image-ocr");

    rmSync("source", { force: true });
    const pdfBytes = buildMinimalPdf();
    writeFileSync("source", pdfBytes);

    const pdfResult = document(pdfBytes, { kind: "document", page: 1 }) as {
      content: {
        pages: { mode: string; page: number; text: string }[];
        total: number;
      };
      processor: string;
    };

    assert.equal(pdfResult.processor, "pdf");
    assert.equal(pdfResult.content.total, 2);
    assert.equal(pdfResult.content.pages[0]?.mode, "text");
    assert.match(pdfResult.content.pages[0]?.text ?? "", /Hello PDF/);
    assert.equal(pdfResult.content.pages[1]?.mode, "ocr");

    rmSync("source", { force: true });
    rmSync("page.png", { force: true });
    writeFileSync("source", buildWav(2));

    const binDirectory = path.join(directory, "bin");
    mkdirSync(binDirectory);
    const whisperPath = path.join(binDirectory, "whisper-cli");

    writeFileSync(
      whisperPath,
      `#!${process.execPath}
import { existsSync, writeFileSync } from "node:fs";
if (!existsSync("segment.wav")) process.exit(2);
writeFileSync("speech.json", JSON.stringify({ transcription: [{ offsets: { from: 0, to: 400 }, text: "tone" }] }));
`,
    );
    chmodSync(whisperPath, 0o755);

    const originalPath = process.env["PATH"];

    await withCleanup(
      () => {
        process.env["PATH"] = `${binDirectory}:${originalPath ?? ""}`;

        assert.throws(() => media(3, 1), /invalid_media_range/);

        assert.deepEqual(media(1, 1), {
          content: [{ endMs: 1400, startMs: 1000, text: "tone" }],
          processor: "wav",
        });
      },
      () => {
        setEnvironment("PATH", originalPath);
      },
    );
  });
});
