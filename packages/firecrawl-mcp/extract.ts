// Offline worker. The parent supplies an isolated working directory and fixed PATH.
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";

import { archive, textDocument } from "./archive.ts";
import { isRecord } from "./guards.ts";
import { inputLimit, OUTPUT_LIMIT } from "./limits.ts";
import { fromAsync } from "./outcome.ts";

type Run = (tool: string, ...arguments_: string[]) => string;

const run: Run = (tool, ...arguments_) =>
  execFileSync(
    process.env["FIRECRAWL_PRLIMIT"] ?? "",
    ["--fsize=50331648", "--", tool, ...arguments_],
    {
      encoding: "utf8",
      killSignal: "SIGKILL",
      maxBuffer: OUTPUT_LIMIT,
      stdio: ["ignore", "pipe", "ignore"],
      timeout: 100_000,
    },
  );

export function pdf(start: number, execute: Run = run) {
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
      text = execute("tesseract", "page.png", "stdout");
      mode = "ocr";
    }

    pages.push({ mode, page, text });
  }

  return { content: { pages, total }, processor: "pdf" };
}

const formats = [
  "-v",
  "error",
  "-protocol_whitelist",
  "file",
  "-format_whitelist",
  "mp3,wav,aac,flac,ogg,mov,matroska,webm",
];

export function audioFormat(raw: string) {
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

  return format["format_name"];
}

export function document(body: Buffer, options: Record<string, unknown>) {
  const header = body.subarray(0, 12).toString("latin1");
  if (header.startsWith("%PDF-")) return pdf(Number(options["page"]));
  if (options["pdfOnly"]) throw new Error("page_requires_pdf");
  if (header.startsWith("PK\u{3}\u{4}")) return archive(body);

  if (header.startsWith(String.raw`{\rtf`)) {
    return {
      content: run("unrtf", "--text", "--nopict", "source"),
      processor: "rtf",
    };
  }

  if (
    ["ffd8ff", "89504e470d0a1a0a", "49492a00", "4d4d002a"].some((prefix) =>
      body.subarray(0, 8).toString("hex").startsWith(prefix),
    ) ||
    (body.length >= 12 && header.startsWith("RIFF") && header.endsWith("WEBP"))
  ) {
    return {
      content: run("tesseract", "source", "stdout"),
      processor: "image-ocr",
    };
  }

  if (options["kind"] !== "text") throw new Error("unsupported_mime");
  return textDocument(body);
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

async function main() {
  const options: unknown = JSON.parse(process.argv[2] ?? "");
  if (!isRecord(options)) throw new Error("invalid_segment");
  const isMedia = options["kind"] === "media";
  const limit = inputLimit(isMedia);
  const chunks: Buffer[] = [];
  let size = 0;

  for await (const chunk of process.stdin) {
    const bytes = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    size += bytes.length;
    if (size > limit) throw new Error("input_limit");
    chunks.push(bytes);
  }

  const body = Buffer.concat(chunks);
  writeFileSync("source", body, { flag: "wx" });

  const result = isMedia
    ? media(Number(options["start"]), Number(options["duration"]))
    : document(body, options);

  const json = JSON.stringify(result);
  if (Buffer.byteLength(json) > OUTPUT_LIMIT) throw new Error("output_limit");
  process.stdout.write(json);
}

function media(start: number, duration: number) {
  const processor = audioFormat(
    run(
      "ffprobe",
      ...formats,
      "-show_entries",
      "stream=codec_type:format=format_name,duration",
      "-of",
      "json",
      "source",
    ),
  );

  run(
    "ffmpeg",
    "-nostdin",
    ...formats,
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
  run(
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
    content: transcript(readFileSync("speech.json", "utf8"), start),
    processor,
  };
}

if (import.meta.main) {
  const outcome = await fromAsync(main);

  if (!outcome.ok) {
    const code =
      outcome.error instanceof Error && /^[a-z_]+$/.test(outcome.error.message)
        ? outcome.error.message
        : "extraction_failed";

    process.stdout.write(JSON.stringify({ code }));
  }
}
