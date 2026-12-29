import { isRecord } from "../ts-lib/guards.ts";
import { OUTPUT_LIMIT } from "./limits.ts";

const exact =
  /^[a-z0-9][a-z0-9!#$&^_.+-]{0,126}\/[a-z0-9][a-z0-9!#$&^_.+-]{0,126}$/;

const family = /^[a-z0-9][a-z0-9!#$&^_.+-]{0,126}\/\*$/;

export function preferences(value: unknown): string[] | undefined {
  if (value === undefined) return undefined;

  if (!Array.isArray(value) || value.length === 0 || value.length > 32) {
    throw new TypeError("mimeTypes requires 1–32 entries");
  }

  const types = value.map((entry: unknown) => {
    const type =
      typeof entry === "string" && entry.length <= 255
        ? entry.trim().toLowerCase()
        : "";

    if (type !== "*/*" && !family.test(type) && !exact.test(type)) {
      throw new TypeError("mimeTypes expects type/subtype, type/* or */*");
    }

    return type;
  });

  return [...new Set(types)].toSorted((a, b) => a.localeCompare(b, "en"));
}

const extensions = new Map(
  Object.entries({
    aac: "audio/aac",
    atom: "application/atom+xml",
    csv: "text/csv",
    docx: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    epub: "application/epub+zip",
    flac: "audio/flac",
    htm: "text/html",
    html: "text/html",
    jpeg: "image/jpeg",
    jpg: "image/jpeg",
    json: "application/json",
    m4a: "audio/mp4",
    md: "text/markdown",
    mkv: "video/x-matroska",
    mp3: "audio/mpeg",
    mp4: "video/mp4",
    odp: "application/vnd.oasis.opendocument.presentation",
    ods: "application/vnd.oasis.opendocument.spreadsheet",
    odt: "application/vnd.oasis.opendocument.text",
    ogg: "audio/ogg",
    pdf: "application/pdf",
    png: "image/png",
    pptx: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    rss: "application/rss+xml",
    rtf: "application/rtf",
    svg: "image/svg+xml",
    tif: "image/tiff",
    tiff: "image/tiff",
    tsv: "text/tab-separated-values",
    txt: "text/plain",
    wav: "audio/wav",
    webm: "video/webm",
    webp: "image/webp",
    xlsx: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    xml: "application/xml",
  }),
);

export function declaredType(value: unknown) {
  if (typeof value !== "string") return null;
  const type = value.split(";", 1)[0]?.trim().toLowerCase();
  return type && exact.test(type) ? type : null;
}

export function evidence(item: unknown, types: readonly string[]) {
  const row: Record<string, unknown> = isRecord(item) ? item : {};

  const declared = declaredType(
    row["mime_type"] ?? row["mimetype"] ?? row["content_type"],
  );

  const url = row["url"];

  const suffix =
    typeof url === "string" && URL.canParse(url)
      ? /\.([a-z0-9]+)$/i.exec(new URL(url).pathname)?.[1]?.toLowerCase()
      : undefined;

  const inferred = extensions.get(suffix ?? "") ?? null;
  const mime = declared ?? inferred;

  const isMatches =
    mime !== null &&
    types.some(
      (pattern) =>
        pattern === "*/*" ||
        pattern === mime ||
        (pattern.endsWith("/*") && mime.startsWith(pattern.slice(0, -1))),
    );

  return { declared, inferred, matches: isMatches, verified: false };
}

const STRUCTURED =
  /^(?:text\/(?:plain|markdown|csv|tab-separated-values|xml)|application\/(?:json|xml|rss\+xml|atom\+xml))$/;

export const isHtml = (type: null | string) =>
  type === "text/html" || type === "application/xhtml+xml";

export const isStructuredText = (type: string) => STRUCTURED.test(type);

const processors = [
  { id: "pdf", supports: (type: string) => type === "application/pdf" },
  {
    id: "structured",
    supports: isStructuredText,
  },
] as const;

export function resource(
  data: Record<string, unknown>,
  url: string,
  hasWebOptions: boolean,
) {
  const meta = data["metadata"];
  if (!isRecord(meta)) return null;
  const declared = declaredType(meta["contentType"] ?? meta["content-type"]);
  if (declared === null || isHtml(declared)) return null;
  const processor = processors.find((entry) => entry.supports(declared));

  const provenance = {
    declared,
    detected: null,
    evidence: "Firecrawl metadata",
    finalUrl: meta["url"] ?? null,
    processor: processor?.id ?? null,
    requestedUrl: url,
    version: 1,
  };

  const fail = (code: string): never => {
    throw new Error(JSON.stringify({ code, ...provenance }));
  };

  if (!processor) return fail("unsupported_mime");
  if (hasWebOptions) return fail("omit_html_options");
  const content = data["markdown"];

  if (typeof content !== "string" || !content.trim()) {
    return fail("empty_extraction");
  }

  if (Buffer.byteLength(content) > OUTPUT_LIMIT) return fail("output_limit");
  return JSON.stringify({
    ...provenance,
    completeness: "unknown",
    content,
    range: null,
    representation: "Firecrawl Markdown",
    warnings: [
      "Upstream conversion may lose layout, page boundaries or data formatting.",
    ],
  });
}
