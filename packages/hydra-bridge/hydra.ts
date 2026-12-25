// Shared Hydra HTTP client, flake revision parsing, and build indexing.

import { readFileSync } from "node:fs";
import { setTimeout as delay } from "node:timers/promises";

export interface ExpectedJobSpec {
  drvPath?: string;
  outputs?: Record<string, string>;
}

export interface HydraBuild {
  buildoutputs?: Record<string, { path?: string }>;
  buildstatus?: null | number;
  drvpath?: null | string;
  finished?: number;
  id: number;
  job?: string;
  starttime?: null | number;
  stoptime?: null | number;
  timestamp?: number;
}

export interface HydraEvaluation {
  flake?: null | string;
  id: number;
  timestamp?: number;
}

export interface HydraFailedStep {
  drvPath: null | string;
  log: null | string;
  machine: null | string;
  stepNumber: number;
}

export interface HydraRunningStep {
  duration: null | string;
  machine: null | string;
  status: string;
  stepNumber: number;
  target: string;
}

export interface IndexedBuilds {
  byJob: Record<string, NormalizedBuild>;
  conflicts: string[];
}

export interface NormalizedBuild {
  buildStatus: null | number;
  drvPath: null | string;
  finished: number;
  id: number;
  outputs: Record<string, string>;
}

export interface RequestOptions {
  body?: unknown;
  headers?: Record<string, string>;
  method?: string;
  redirect?: "error" | "follow" | "manual";
  timeoutMs?: number;
}

export interface SyncJobsetsOptions {
  branches: readonly string[];
  checkInterval: number;
  displayName?: string;
  hydraUrl: string;
  keepNumber: number;
  password: string;
  project: string;
  repositoryUrl: string;
  waitSeconds?: number;
}

export interface TriggerOptions {
  allowedBranches: readonly string[];
  branch: string;
  force?: boolean;
  hydraUrl: string;
  password: string;
  project: string;
  username?: string;
}

const REVISION_RE = /^[0-9a-f]{40}$/i;
const DEFAULT_TIMEOUT_MS = 30_000;

export class HttpError extends Error {
  readonly status: number;

  constructor(status: number, message: string) {
    super(message);
    this.name = "HttpError";
    this.status = status;
  }
}

export const isTransientFetchError = (error: unknown): boolean => {
  if (error instanceof HttpError) {
    return error.status === 429 || error.status >= 500;
  }

  // Only match network failures from fetch(); other TypeErrors indicate bugs.
  if (error instanceof TypeError) return error.message === "fetch failed";

  return (
    error instanceof Error &&
    (error.name === "AbortError" || error.name === "TimeoutError")
  );
};

export const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

export const compareCodeUnit = (left: string, right: string): number => {
  if (left < right) return -1;
  if (left > right) return 1;

  return 0;
};

export const trimTrailingSlash = (url: string): string => {
  let end = url.length;
  while (end > 0 && url.codePointAt(end - 1) === 47) end -= 1;
  return url.slice(0, end);
};

// Single-line credential files (systemd LoadCredential or SOPS secret paths):
// strip at most one trailing line ending, rejecting empty or multiline files.
export const readSecretFile = (filePath: string): string => {
  let secret = readFileSync(filePath, "utf8");
  if (secret.endsWith("\n")) secret = secret.slice(0, -1);
  if (secret.endsWith("\r")) secret = secret.slice(0, -1);

  if (secret === "" || secret.includes("\n") || secret.includes("\r")) {
    throw new Error(`invalid secret file: ${filePath}`);
  }

  return secret;
};

export const parseFlakeRevision = (
  flakeUri: null | string | undefined,
): null | string => {
  if (typeof flakeUri !== "string" || flakeUri === "") return null;

  try {
    const parsed = new URL(flakeUri);
    const revisions = parsed.searchParams.getAll("rev");
    const first = revisions[0];

    if (first === undefined || revisions.length !== 1) return null;

    return REVISION_RE.test(first) ? first.toLowerCase() : null;
  } catch {
    return null;
  }
};

export const extractOutputs = (build: HydraBuild): Record<string, string> => {
  const raw = build.buildoutputs;
  if (!isRecord(raw)) return {};

  const entries: [string, string][] = [];

  for (const name of Object.keys(raw).toSorted(compareCodeUnit)) {
    const info = raw[name];

    if (isRecord(info) && typeof info["path"] === "string") {
      entries.push([name, info["path"]]);
    }
  }

  return Object.fromEntries(entries);
};

export const areRecordsEqual = (
  left: Record<string, string>,
  right: Record<string, string>,
): boolean => {
  const leftKeys = Object.keys(left);
  const rightKeys = Object.keys(right);
  return (
    leftKeys.length === rightKeys.length &&
    leftKeys.every((key) => left[key] === right[key])
  );
};

export const indexBuilds = (
  rawBuilds: readonly HydraBuild[],
): IndexedBuilds => {
  const byJob: Record<string, NormalizedBuild> = {};
  const conflicts = new Set<string>();
  const ordered = rawBuilds.toSorted((left, right) => {
    const jobOrder = compareCodeUnit(left.job ?? "", right.job ?? "");
    return jobOrder === 0 ? left.id - right.id : jobOrder;
  });

  for (const build of ordered) {
    if (typeof build.job !== "string" || build.job === "") continue;

    const normalized: NormalizedBuild = {
      buildStatus: build.buildstatus ?? null,
      drvPath: build.drvpath ?? null,
      finished: build.finished ?? 0,
      id: build.id,
      outputs: extractOutputs(build),
    };
    const previous = byJob[build.job];

    if (
      previous !== undefined &&
      (previous.drvPath !== normalized.drvPath ||
        previous.buildStatus !== normalized.buildStatus ||
        !areRecordsEqual(previous.outputs, normalized.outputs))
    ) {
      conflicts.add(build.job);
    }

    byJob[build.job] = normalized;
  }

  return {
    byJob,
    conflicts: [...conflicts].toSorted(compareCodeUnit),
  };
};

export const assertHttpUrl = (url: string): URL => {
  const parsed = new URL(url);

  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
    throw new Error(`unsupported URL scheme: ${url}`);
  }

  return parsed;
};

export const assertWsUrl = (url: string): URL => {
  const parsed = new URL(url);

  if (parsed.protocol !== "ws:" && parsed.protocol !== "wss:") {
    throw new Error(`unsupported WebSocket URL scheme: ${url}`);
  }

  return parsed;
};

export const extractCookieHeader = (headers: Headers): string =>
  headers
    .getSetCookie()
    .map((entry) => entry.split(";", 1)[0]?.trim() ?? "")
    .filter((pair) => pair !== "")
    .join("; ");

export const httpRequest = async (
  url: string,
  options: RequestOptions = {},
): Promise<{ data: unknown; headers: Headers }> => {
  assertHttpUrl(url);
  const headers: Record<string, string> = {
    Accept: "application/json",
    ...options.headers,
  };
  const init: RequestInit = {
    headers,
    method: options.method ?? "GET",
    redirect: options.redirect ?? "follow",
    signal: AbortSignal.timeout(options.timeoutMs ?? DEFAULT_TIMEOUT_MS),
  };

  if (options.body !== undefined) {
    headers["Content-Type"] = "application/json";
    init.body = JSON.stringify(options.body);
  }

  const response = await fetch(url, init);
  const text = await response.text();
  const isRedirectAllowed =
    options.redirect === "manual" &&
    response.status >= 300 &&
    response.status < 400;

  if (!isRedirectAllowed && !response.ok) {
    throw new HttpError(
      response.status,
      `HTTP ${response.status} for ${init.method ?? "GET"} ${url}: ${text.slice(0, 200)}`,
    );
  }

  return {
    data: text === "" ? null : (JSON.parse(text) as unknown),
    headers: response.headers,
  };
};

export const httpJson = async (
  url: string,
  options: RequestOptions = {},
): Promise<unknown> => {
  const { data } = await httpRequest(url, options);
  return data;
};

export const fetchJobsetEvaluations = async (
  hydraUrl: string,
  project: string,
  jobset: string,
): Promise<HydraEvaluation[]> => {
  const base = trimTrailingSlash(hydraUrl);
  const payload = await httpJson(`${base}/jobset/${project}/${jobset}/evals`);
  return isRecord(payload) && Array.isArray(payload["evals"])
    ? payload["evals"].filter(
        (entry): entry is HydraEvaluation =>
          isRecord(entry) && typeof entry["id"] === "number",
      )
    : [];
};

export const fetchEvaluationBuilds = async (
  hydraUrl: string,
  evaluationId: number,
): Promise<HydraBuild[]> => {
  const base = trimTrailingSlash(hydraUrl);
  const payload = await httpJson(`${base}/eval/${evaluationId}/builds`);
  return Array.isArray(payload)
    ? payload.filter(
        (entry): entry is HydraBuild =>
          isRecord(entry) && typeof entry["id"] === "number",
      )
    : [];
};

export const fetchBuild = async (
  hydraUrl: string,
  buildId: number,
): Promise<HydraBuild> => {
  const base = trimTrailingSlash(hydraUrl);
  const payload = await httpJson(`${base}/build/${buildId}`);

  if (!isRecord(payload) || typeof payload["id"] !== "number") {
    throw new Error(`unexpected /build/${buildId} payload`);
  }

  return payload as unknown as HydraBuild;
};

export const fetchBuildLog = async (
  hydraUrl: string,
  buildId: number,
): Promise<null | string> => {
  const base = trimTrailingSlash(hydraUrl);
  const url = `${base}/build/${buildId}/log/raw`;
  assertHttpUrl(url);
  const response = await fetch(url, {
    redirect: "follow",
    signal: AbortSignal.timeout(DEFAULT_TIMEOUT_MS),
  });

  if (response.status === 404) return null;

  if (!response.ok) {
    throw new HttpError(
      response.status,
      `HTTP ${response.status} for GET ${url}`,
    );
  }

  return response.text();
};

const fetchTextOptional = async (
  url: string,
  accept = "*/*",
): Promise<null | string> => {
  assertHttpUrl(url);
  const response = await fetch(url, {
    headers: { Accept: accept },
    redirect: "follow",
    signal: AbortSignal.timeout(DEFAULT_TIMEOUT_MS),
  });

  return response.status === 404 || !response.ok ? null : response.text();
};

export const extractFailedStepNumbers = (
  buildHtml: string,
  buildId: number,
): number[] => {
  const marker = "<h3>Failed build steps</h3>";
  const start = buildHtml.indexOf(marker);
  if (start === -1) return [];

  const tableEnd = buildHtml.indexOf("</table>", start);
  const section =
    tableEnd === -1 ? buildHtml.slice(start) : buildHtml.slice(start, tableEnd);
  const pattern = new RegExp(
    String.raw`/build/${buildId}/step/(\d+)/log/raw`,
    "g",
  );
  const seen = new Set<number>();

  for (const match of section.matchAll(pattern)) {
    const rawNumber = match[1];
    if (rawNumber !== undefined) seen.add(Number(rawNumber));
  }

  return [...seen].toSorted((left, right) => left - right);
};

export const fetchFailedSteps = async (
  hydraUrl: string,
  buildId: number,
): Promise<HydraFailedStep[]> => {
  const base = trimTrailingSlash(hydraUrl);
  const html = await fetchTextOptional(`${base}/build/${buildId}`, "text/html");
  if (html === null) return [];

  const stepNumbers = extractFailedStepNumbers(html, buildId);
  const steps: HydraFailedStep[] = [];

  for (const stepNumber of stepNumbers) {
    let drvPath: null | string = null;
    let machine: null | string = null;

    try {
      const info = await httpJson(
        `${base}/build/${buildId}/step/${stepNumber}`,
      );

      if (isRecord(info)) {
        if (typeof info["drvpath"] === "string") drvPath = info["drvpath"];
        if (typeof info["machine"] === "string") machine = info["machine"];
      }
    } catch {
      // Fall back to step number + raw log if metadata JSON is unavailable.
    }

    const log = await fetchTextOptional(
      `${base}/build/${buildId}/step/${stepNumber}/log/raw`,
    );
    steps.push({ drvPath, log, machine, stepNumber });
  }

  return steps;
};

const stripHtmlTags = (raw: string): string => {
  let out = "";
  let isInTag = false;

  for (const ch of raw) {
    if (ch === "<") {
      isInTag = true;
      out += " ";
    } else if (ch === ">") {
      isInTag = false;
    } else if (!isInTag) {
      out += ch;
    }
  }

  return out;
};

const cleanHtmlText = (raw: string): string =>
  stripHtmlTags(raw.replaceAll("&nbsp;", " ")).replaceAll(/\s+/g, " ").trim();

const extractTableCells = (rowHtml: string): string[] => {
  const cells: string[] = [];

  for (const part of rowHtml.split("<td").slice(1)) {
    const start = part.indexOf(">");
    const end = part.indexOf("</td>");

    if (start !== -1 && end !== -1 && end > start) {
      cells.push(part.slice(start + 1, end));
    }
  }

  return cells;
};

const formatStepTarget = (rawTargetCell: string): string => {
  const cleaned = cleanHtmlText(rawTargetCell).replace(/^Build of\s+/i, "");
  return cleaned.replace(/^\/nix\/store\/[0-9a-z]{32}-/, "");
};

const extractStepStatus = (rawStatusCell: string): string => {
  const strongStart = rawStatusCell.indexOf("<strong>");
  const strongEnd = rawStatusCell.indexOf("</strong>", strongStart);

  if (strongStart !== -1 && strongEnd !== -1) {
    return cleanHtmlText(rawStatusCell.slice(strongStart + 8, strongEnd));
  }

  const text = cleanHtmlText(rawStatusCell);
  const parenIndex = text.indexOf("(");
  return (parenIndex === -1 ? text : text.slice(0, parenIndex)).trim();
};

const parseRunningStepRow = (
  row: string,
  stepPattern: RegExp,
): HydraRunningStep | null => {
  const [stepCell, targetCell, durationCell, machineCell, statusCell] =
    extractTableCells(row);
  if (stepCell === undefined || targetCell === undefined) return null;

  const stepMatch = stepPattern.exec(stepCell);
  if (stepMatch?.[1] === undefined) return null;

  const duration =
    durationCell === undefined ? "" : cleanHtmlText(durationCell);
  const machine = machineCell === undefined ? "" : cleanHtmlText(machineCell);
  const status =
    statusCell === undefined ? "Running" : extractStepStatus(statusCell);

  return {
    duration: duration === "" ? null : duration,
    machine: machine === "" ? null : machine,
    status: status === "" ? "Running" : status,
    stepNumber: Number(stepMatch[1]),
    target: formatStepTarget(targetCell),
  };
};

export const extractRunningSteps = (
  buildHtml: string,
  buildId: number,
): HydraRunningStep[] => {
  const marker = "<h3>Running build steps</h3>";
  const start = buildHtml.indexOf(marker);
  if (start === -1) return [];

  const tableEnd = buildHtml.indexOf("</table>", start);
  const section =
    tableEnd === -1 ? buildHtml.slice(start) : buildHtml.slice(start, tableEnd);
  const bodyStart = section.indexOf("<tbody>");
  const body = bodyStart === -1 ? section : section.slice(bodyStart);
  const stepPattern = new RegExp(String.raw`/build/${buildId}/step/(\d+)`);
  const steps: HydraRunningStep[] = [];

  for (const row of body.split("<tr").slice(1)) {
    const parsed = parseRunningStepRow(row, stepPattern);
    if (parsed !== null) steps.push(parsed);
  }

  return steps.toSorted((left, right) => left.stepNumber - right.stepNumber);
};

export const fetchRunningSteps = async (
  hydraUrl: string,
  buildId: number,
): Promise<HydraRunningStep[]> => {
  const base = trimTrailingSlash(hydraUrl);
  const html = await fetchTextOptional(`${base}/build/${buildId}`, "text/html");
  return html === null ? [] : extractRunningSteps(html, buildId);
};

export const waitForHydra = async (
  hydraUrl: string,
  waitSeconds: number,
): Promise<void> => {
  const base = trimTrailingSlash(hydraUrl);
  const deadline = Date.now() + waitSeconds * 1000;

  while (true) {
    try {
      await httpJson(`${base}/`, { timeoutMs: 2000 });
      return;
    } catch (error) {
      if (Date.now() >= deadline) throw error;
      await delay(500);
    }
  }
};

export const hydraLogin = async (
  hydraUrl: string,
  password: string,
  username = "admin",
): Promise<string> => {
  const base = trimTrailingSlash(hydraUrl);
  // Hydra's POST /login responds with 302 Found -> /current-user plus
  // Set-Cookie; disable auto-redirect so fetch does not follow without cookies.
  const { headers } = await httpRequest(`${base}/login`, {
    body: { password, username },
    headers: { Origin: base, Referer: base },
    method: "POST",
    redirect: "manual",
  });
  const cookie = extractCookieHeader(headers);

  if (cookie === "") {
    throw new Error("Hydra login succeeded without setting a session cookie");
  }

  return cookie;
};

export const syncJobsets = async (
  options: SyncJobsetsOptions,
): Promise<void> => {
  const base = trimTrailingSlash(options.hydraUrl);

  if ((options.waitSeconds ?? 0) > 0) {
    await waitForHydra(base, options.waitSeconds ?? 0);
  }

  const cookie = await hydraLogin(base, options.password);
  const authHeaders = { Cookie: cookie, Origin: base, Referer: base };

  await httpRequest(`${base}/project/${options.project}`, {
    body: {
      displayname: options.displayName ?? "NixOS Gang",
      enabled: "1",
      visible: "1",
    },
    headers: authHeaders,
    method: "PUT",
  });

  const repositoryUrl = trimTrailingSlash(options.repositoryUrl);

  for (const branch of options.branches) {
    await httpRequest(`${base}/jobset/${options.project}/${branch}`, {
      body: {
        checkinterval: String(options.checkInterval),
        description: `Gang flake (${branch})`,
        enabled: "1",
        flake: `git+${repositoryUrl}?ref=${branch}`,
        keepnr: String(options.keepNumber),
        type: 1,
        visible: "1",
      },
      headers: authHeaders,
      method: "PUT",
    });
  }
};

export const triggerJobset = async (
  options: TriggerOptions,
): Promise<unknown> => {
  if (!options.allowedBranches.includes(options.branch)) {
    throw new Error(
      `unsupported ref '${options.branch}' (expected ${options.allowedBranches.join(" or ")})`,
    );
  }

  const base = trimTrailingSlash(options.hydraUrl);
  const cookie = await hydraLogin(
    base,
    options.password,
    options.username ?? "admin",
  );

  const jobsetKey = encodeURIComponent(`${options.project}:${options.branch}`);
  const forceQuery = options.force === true ? "&force=1" : "";

  return httpJson(`${base}/api/push?jobsets=${jobsetKey}${forceQuery}`, {
    headers: { Cookie: cookie, Origin: base, Referer: base },
    method: "POST",
  });
};
