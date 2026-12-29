import { request } from "node:http";

import { execFileWithStdin } from "../ts-lib/cli.ts";
import { readStreamBytes } from "../ts-lib/fs.ts";
import { isRecord } from "../ts-lib/guards.ts";
import { parseJson, Result, withCleanup } from "../ts-lib/outcome.ts";
import { attemptSignal, scheduled } from "./execution.ts";
import { inputLimit, OUTPUT_LIMIT } from "./limits.ts";
import { declaredType, isHtml, isStructuredText } from "./mime.ts";

const socketPath = process.env["FIRECRAWL_RESOURCE_SOCKET"];
const speechModel = process.env["FIRECRAWL_SPEECH_MODEL"];

interface Sandbox {
  limits: string;
  model: string | undefined;
  processors: string;
  worker: string;
}

type Segment = NonNullable<ReturnType<typeof selection>>;

export function extract(url: string, segment: Segment) {
  const isMedia = segment.kind === "media";
  if (isMedia && !speechModel) throw new Error("speech_model_unavailable");
  return scheduled(isMedia ? "media" : "document", url, async () => {
    const { body, declared, finalUrl } = await retrieve(url, isMedia);

    const isText =
      declared !== null &&
      (isStructuredText(declared) || declared === "image/svg+xml");

    const result = await parse(
      body,
      isText && !isMedia ? { ...segment, kind: "text" } : segment,
    );

    const envelope = JSON.stringify({
      declared,
      finalUrl,
      requestedUrl: url,
      segment,
      version: 1,
      ...result,
      completeness: "unknown",
      warnings: [
        isMedia
          ? "Audio only. Automatic transcription may contain errors."
          : "Layout and non-text elements may be lost.",
      ],
    });

    if (result["code"]) throw new Error(envelope);
    return envelope;
  });
}

export function sandboxArguments(
  segment: Segment,
  { limits, model, processors, worker }: Sandbox,
) {
  return [
    "--unshare-all",
    "--die-with-parent",
    "--new-session",
    "--clearenv",
    "--ro-bind",
    "/nix/store",
    "/nix/store",
    "--dev",
    "/dev",
    "--proc",
    "/proc",
    "--size",
    "402653184",
    "--tmpfs",
    "/tmp",
    "--chdir",
    "/tmp",
    "--setenv",
    "PATH",
    processors,
    "--setenv",
    "OMP_THREAD_LIMIT",
    "2",
    ...(model && segment.kind === "media"
      ? ["--ro-bind", model, "/model"]
      : []),
    "--setenv",
    "FIRECRAWL_PRLIMIT",
    limits,
    limits,
    "--cpu=110",
    "--as=2147483648",
    `--fsize=${inputLimit(true)}`,
    "--",
    process.execPath,
    "--max-old-space-size=384",
    "--disable-wasm-trap-handler",
    worker,
    JSON.stringify(segment),
  ];
}

export function selection(value: unknown) {
  if (value === undefined) return null;
  if (typeof value !== "string") throw new TypeError("invalid segment");
  if (value === "document") return { kind: "document", page: 1 };
  const pages = /^page:([1-9]\d{0,5})$/.exec(value);
  if (pages) return { kind: "document", page: Number(pages[1]), pdfOnly: true };
  const time = /^seconds:(\d{1,7})-(\d{1,7})$/.exec(value);

  if (time) {
    const start = Number(time[1]);
    const duration = Number(time[2]) - start;

    if (duration > 0 && duration <= 900) {
      return { duration, kind: "media", start };
    }
  }

  throw new Error(
    "segment expects document, page:N or seconds:START-END (1–900 seconds)",
  );
}

async function parse(body: Buffer, segment: Segment) {
  const binary = process.env["FIRECRAWL_SANDBOX"];
  const worker = process.env["FIRECRAWL_EXTRACT"];
  const limits = process.env["FIRECRAWL_PRLIMIT"];
  if (!binary || !worker || !limits) throw new Error("processor_unavailable");

  const arguments_ = sandboxArguments(segment, {
    limits,
    model: speechModel,
    processors: process.env["FIRECRAWL_PROCESSORS"] ?? "",
    worker,
  });

  const timeout = 110_000;

  const stdout = await execFileWithStdin(
    binary,
    arguments_,
    body,
    {
      killSignal: "SIGKILL",
      maxBuffer: OUTPUT_LIMIT,
      signal: attemptSignal(timeout),
      timeout,
    },
    "parser_failed",
  );

  const parsed = parseJson(stdout);
  if (Result.isFailure(parsed)) throw parsed.failure;
  if (!isRecord(parsed.success)) throw new Error("invalid_parser_result");
  return parsed.success;
}

// Only an operator-provisioned policy service may resolve URLs. No direct fallback.
async function retrieve(url: string, isMedia: boolean) {
  if (!socketPath?.startsWith("/")) {
    throw new Error("resource_service_unavailable");
  }

  const response = await new Promise<import("node:http").IncomingMessage>(
    (resolve, reject) => {
      const request_ = request(
        {
          headers: {
            "accept-encoding": "identity",
            "content-type": "application/json",
          },
          method: "POST",
          path: "/resource",
          signal: attemptSignal(30_000),
          socketPath,
        },
        resolve,
      );

      request_.on("error", reject);
      request_.end(JSON.stringify({ url }));
    },
  );

  return await withCleanup(
    async () => {
      const status = response.statusCode ?? 0;

      if (
        status !== 200 ||
        response.headers["x-resource-policy"] !== "allowed"
      ) {
        throw new Error("resource_rejected HTTP " + status);
      }

      const finalUrl = response.headers["x-final-url"];

      if (typeof finalUrl !== "string" || !URL.canParse(finalUrl)) {
        throw new Error("missing_final_url");
      }

      const parsed = new URL(finalUrl);

      if (
        !/^https?:$/.test(parsed.protocol) ||
        parsed.username ||
        parsed.password
      ) {
        throw new Error("invalid_final_url");
      }

      const declared = declaredType(response.headers["content-type"]);
      if (isHtml(declared)) throw new Error("segment_requires_non_html");

      if (
        response.headers["content-encoding"] &&
        response.headers["content-encoding"] !== "identity"
      ) {
        throw new Error("encoded_body");
      }

      const body = await readStreamBytes(response, inputLimit(isMedia));
      return { body, declared, finalUrl };
    },
    () => {
      response.destroy();
    },
  );
}
