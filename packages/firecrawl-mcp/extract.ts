// Offline worker. The parent supplies an isolated working directory and fixed PATH.
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, writeFileSync } from "node:fs";

import { readStreamBytes } from "../ts-lib/fs.ts";
import { isRecord } from "../ts-lib/guards.ts";
import { fromAsync, Result } from "../ts-lib/outcome.ts";
import { archive, textDocument } from "./archive.ts";
import {
  FILE_LIMIT,
  inputLimit,
  MAX_IMAGE_DIMENSION,
  MAX_IMAGE_PIXELS,
  OUTPUT_LIMIT,
} from "./limits.ts";

export interface Dimensions {
  readonly height: number;
  readonly width: number;
}

type Run = (tool: string, ...arguments_: string[]) => string;

const FORMATS = [
  "-v",
  "error",
  "-protocol_whitelist",
  "file",
  "-format_whitelist",
  "mp3,wav,aac,flac,ogg,mov,matroska,webm",
];

const JPEG_SOF_MARKERS = new Set([
  0xc0, 0xc1, 0xc2, 0xc3, 0xc5, 0xc6, 0xc7, 0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf,
]);

const run: Run = (tool, ...arguments_) =>
  execFileSync(
    process.env["FIRECRAWL_PRLIMIT"] ?? "",
    [`--fsize=${FILE_LIMIT}`, "--", tool, ...arguments_],
    {
      encoding: "utf8",
      killSignal: "SIGKILL",
      maxBuffer: OUTPUT_LIMIT,
      stdio: ["ignore", "pipe", "ignore"],
      timeout: 100_000,
    },
  );

export function assertPixelBudget(dimensions: Dimensions | null): void {
  if (dimensions === null) throw new Error("invalid_image");

  if (
    dimensions.width < 1 ||
    dimensions.height < 1 ||
    dimensions.width > MAX_IMAGE_DIMENSION ||
    dimensions.height > MAX_IMAGE_DIMENSION ||
    dimensions.width * dimensions.height > MAX_IMAGE_PIXELS
  ) {
    throw new Error("image_pixel_limit");
  }
}

export function audioFormat(raw: string) {
  return probeMedia(raw).processor;
}

export function document(
  body: Buffer,
  options: Record<string, unknown>,
  execute: Run = run,
) {
  const header = body.subarray(0, 12).toString("latin1");
  if (header.startsWith("%PDF-")) return pdf(Number(options["page"]), execute);
  if (options["pdfOnly"]) throw new Error("page_requires_pdf");
  if (header.startsWith("PK\u{3}\u{4}")) return archive(body);

  if (header.startsWith(String.raw`{\rtf`)) {
    return {
      content: execute("unrtf", "--text", "--nopict", "source"),
      processor: "rtf",
    };
  }

  if (
    ["ffd8ff", "89504e470d0a1a0a", "49492a00", "4d4d002a"].some((prefix) =>
      body.subarray(0, 8).toString("hex").startsWith(prefix),
    ) ||
    (body.length >= 12 && header.startsWith("RIFF") && header.endsWith("WEBP"))
  ) {
    assertPixelBudget(imageDimensions(body));
    return {
      content: execute("tesseract", "source", "stdout"),
      processor: "image-ocr",
    };
  }

  if (options["kind"] !== "text") throw new Error("unsupported_mime");
  return textDocument(body);
}

export function imageDimensions(body: Uint8Array): Dimensions | null {
  const buffer = Buffer.isBuffer(body)
    ? body
    : Buffer.from(body.buffer, body.byteOffset, body.byteLength);

  return (
    pngDimensions(buffer) ??
    jpegDimensions(buffer) ??
    webpDimensions(buffer) ??
    tiffDimensions(buffer)
  );
}

export function media(
  start: number,
  duration: number,
  execute: Run = run,
  readSpeech: () => string = () => readFileSync("speech.json", "utf8"),
) {
  const info = probeMedia(
    execute(
      "ffprobe",
      ...FORMATS,
      "-show_entries",
      "stream=codec_type:format=format_name,duration",
      "-of",
      "json",
      "source",
    ),
  );

  if (info.duration !== null && start >= info.duration) {
    throw new Error("invalid_media_range");
  }

  execute(
    "ffmpeg",
    "-nostdin",
    ...FORMATS,
    "-ss",
    String(start),
    "-i",
    "source",
    "-t",
    String(duration),
    "-vn",
    "-ac",
    "1",
    "-ar",
    "16000",
    "segment.wav",
  );
  execute(
    "whisper-cli",
    "-m",
    "/model",
    "-l",
    "auto",
    "-f",
    "segment.wav",
    "-oj",
    "-of",
    "speech",
    "-t",
    "2",
  );
  return {
    content: transcript(readSpeech(), start),
    processor: info.processor,
  };
}

export function pdf(
  start: number,
  execute: Run = run,
  inspectRenderedPage: () => void = () => {
    if (existsSync("page.png")) {
      assertPixelBudget(imageDimensions(readFileSync("page.png")));
    }
  },
) {
  const info = execute("pdfinfo", "source");
  const total = Number(/^Pages:\s+(\d+)/m.exec(info)?.[1]);

  if (!Number.isSafeInteger(total) || start < 1 || start > total) {
    throw new Error("invalid_page");
  }

  const pages = [];

  for (let page = start; page <= Math.min(total, start + 9); page++) {
    const bounds = ["-f", String(page), "-l", String(page)];
    let text = execute("pdftotext", ...bounds, "-layout", "source", "-");
    let mode = "text";

    if (!text.trim()) {
      execute(
        "pdftoppm",
        ...bounds,
        "-singlefile",
        "-scale-to",
        "2400",
        "-png",
        "source",
        "page",
      );
      inspectRenderedPage();
      text = execute("tesseract", "page.png", "stdout");
      mode = "ocr";
    }

    pages.push({ mode, page, text });
  }

  return { content: { pages, total }, processor: "pdf" };
}

export function probeMedia(raw: string): {
  readonly duration: null | number;
  readonly processor: string;
} {
  const probe: unknown = JSON.parse(raw);

  if (
    !isRecord(probe) ||
    !Array.isArray(probe["streams"]) ||
    probe["streams"].every(
      (stream: unknown) =>
        !(isRecord(stream) && stream["codec_type"] === "audio"),
    )
  ) {
    throw new Error("no_audio");
  }

  const format = probe["format"];

  if (!isRecord(format) || typeof format["format_name"] !== "string") {
    throw new Error("invalid_media");
  }

  const rawDuration = format["duration"];
  const parsed = rawDuration === undefined ? NaN : Number(rawDuration);

  return {
    duration: Number.isFinite(parsed) && parsed >= 0 ? parsed : null,
    processor: format["format_name"],
  };
}

export function transcript(raw: string, start: number) {
  const speech: unknown = JSON.parse(raw);

  if (!isRecord(speech) || !Array.isArray(speech["transcription"])) {
    throw new Error("invalid_transcript");
  }

  return speech["transcription"].map((item: unknown) => {
    if (!isRecord(item) || typeof item["text"] !== "string") {
      throw new Error("invalid_transcript");
    }

    const offsets = item["offsets"];

    if (
      !isRecord(offsets) ||
      typeof offsets["from"] !== "number" ||
      typeof offsets["to"] !== "number"
    ) {
      throw new Error("invalid_transcript");
    }

    return {
      endMs: start * 1000 + offsets["to"],
      startMs: start * 1000 + offsets["from"],
      text: item["text"],
    };
  });
}

function jpegDimensions(body: Uint8Array): Dimensions | null {
  if (body.length < 4 || body[0] !== 0xff || body[1] !== 0xd8) return null;
  let offset = 2;

  while (offset + 3 < body.length && body[offset] === 0xff) {
    offset = nextJpegMarkerOffset(body, offset);
    const marker = body[offset];
    if (marker === undefined || [0xd9, 0xda].includes(marker)) break;
    offset += 1;
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) continue;
    const length = jpegSegmentLength(body, offset);
    if (length === null) break;

    if (JPEG_SOF_MARKERS.has(marker) && offset + 6 < body.length) {
      return {
        height: (body[offset + 3]! << 8) | body[offset + 4]!,
        width: (body[offset + 5]! << 8) | body[offset + 6]!,
      };
    }

    offset += length;
  }

  return null;
}

function jpegSegmentLength(body: Uint8Array, offset: number) {
  if (offset + 1 >= body.length) return null;
  const length = (body[offset]! << 8) | body[offset + 1]!;
  return length < 2 || offset + length > body.length ? null : length;
}

async function main() {
  const options: unknown = JSON.parse(process.argv[2] ?? "");
  if (!isRecord(options)) throw new Error("invalid_segment");
  const isMedia = options["kind"] === "media";
  const body = await readStreamBytes(process.stdin, inputLimit(isMedia));
  writeFileSync("source", body, { flag: "wx" });

  const result = isMedia
    ? media(Number(options["start"]), Number(options["duration"]))
    : document(body, options);

  const json = JSON.stringify(result);
  if (Buffer.byteLength(json) > OUTPUT_LIMIT) throw new Error("output_limit");
  process.stdout.write(json);
}

function nextJpegMarkerOffset(body: Uint8Array, start: number) {
  let offset = start;

  while (offset < body.length && body[offset] === 0xff) {
    offset += 1;
  }

  return offset;
}

function pngDimensions(body: Buffer): Dimensions | null {
  if (
    body.length < 24 ||
    body.subarray(0, 8).toString("hex") !== "89504e470d0a1a0a" ||
    body.subarray(12, 16).toString("ascii") !== "IHDR"
  ) {
    return null;
  }

  return {
    height: body.readUInt32BE(20),
    width: body.readUInt32BE(16),
  };
}

function tiffDimensions(body: Buffer): Dimensions | null {
  if (body.length < 8) return null;
  const endian = body.subarray(0, 4).toString("hex");
  const isLittle = endian === "49492a00";
  const isBig = endian === "4d4d002a";
  if (!isLittle && !isBig) return null;
  const view = new DataView(body.buffer, body.byteOffset, body.byteLength);
  const ifdOffset = view.getUint32(4, isLittle);
  if (ifdOffset + 2 > body.length) return null;
  const count = view.getUint16(ifdOffset, isLittle);
  let width: number | undefined;
  let height: number | undefined;

  for (let index = 0; index < count; index++) {
    const entryOffset = ifdOffset + 2 + index * 12;
    if (entryOffset + 12 > body.length) break;
    const pair = tiffTagPair(view, entryOffset, isLittle);
    if (!pair) continue;
    if (pair[0] === 256) width = pair[1];
    else height = pair[1];
  }

  return width === undefined || height === undefined ? null : { height, width };
}

function tiffTagPair(
  view: DataView,
  entryOffset: number,
  isLittle: boolean,
): [number, number] | null {
  const tag = view.getUint16(entryOffset, isLittle);
  const fieldType = view.getUint16(entryOffset + 2, isLittle);
  const valueCount = view.getUint32(entryOffset + 4, isLittle);

  if (
    valueCount !== 1 ||
    ![256, 257].includes(tag) ||
    ![3, 4].includes(fieldType)
  ) {
    return null;
  }

  const value =
    fieldType === 3
      ? view.getUint16(entryOffset + 8, isLittle)
      : view.getUint32(entryOffset + 8, isLittle);

  return [tag, value];
}

function webpDimensions(body: Buffer): Dimensions | null {
  if (
    body.length < 30 ||
    body.subarray(0, 4).toString("ascii") !== "RIFF" ||
    body.subarray(8, 12).toString("ascii") !== "WEBP"
  ) {
    return null;
  }

  const chunk = body.subarray(12, 16).toString("ascii");

  if (chunk === "VP8X") {
    const width = 1 + (body[24]! | (body[25]! << 8) | (body[26]! << 16));
    const height = 1 + (body[27]! | (body[28]! << 8) | (body[29]! << 16));
    return { height, width };
  }

  if (
    chunk === "VP8 " &&
    body[23] === 0x9d &&
    body[24] === 0x01 &&
    body[25] === 0x2a
  ) {
    return {
      height: body.readUInt16LE(28) & 0x3f_ff,
      width: body.readUInt16LE(26) & 0x3f_ff,
    };
  }

  if (chunk === "VP8L" && body[20] === 0x2f) {
    const bits =
      body[21]! | (body[22]! << 8) | (body[23]! << 16) | (body[24]! << 24);

    return {
      height: ((bits >>> 14) & 0x3f_ff) + 1,
      width: (bits & 0x3f_ff) + 1,
    };
  }

  return null;
}

if (import.meta.main) {
  const outcome = await fromAsync(main);

  if (Result.isFailure(outcome)) {
    const code =
      outcome.failure instanceof Error &&
      /^[a-z_]+$/.test(outcome.failure.message)
        ? outcome.failure.message
        : "extraction_failed";

    process.stdout.write(JSON.stringify({ code }));
  }
}
