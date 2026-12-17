// Pure Hydra CD deploy gate (separate from HTTP fetching):
// - Verifies exact repository + 40-hex revision attribution
// - Rejects missing, stale, ambiguous, malformed, or conflicting Hydra evals
// - Requires succeeded nixos-<host> + deploy-<host> with exact drv/out parity
// - Verifies full transitive signed .narinfo closures (Ed25519) in the cache
// - Evaluates each host independently for mixed host success / failure isolation

import { createPublicKey, type KeyObject, verify } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import path from "node:path";

import {
  areRecordsEqual,
  assertHttpUrl,
  compareCodeUnit,
  fetchEvaluationBuilds,
  fetchJobsetEvaluations,
  type HydraBuild,
  type HydraEvaluation,
  indexBuilds,
  isRecord,
  type NormalizedBuild,
  parseFlakeRevision,
  trimTrailingSlash,
} from "./hydra.ts";

export interface DecideDeployInput {
  buildsByEvaluation: ReadonlyMap<number, readonly HydraBuild[]>;
  evaluations: readonly HydraEvaluation[];
  expectedByHost: Readonly<Record<string, ExpectedHostPaths>>;
  hosts: readonly string[];
  narinfos: ReadonlyMap<string, null | string>;
  repository: string;
  revision: string;
  trustedPublicKeys: readonly string[];
}

export interface DeployRunResult {
  hosts: Record<string, HostDeployDecision>;
  repository: string;
  revision: string;
}

export interface ExpectedHostPaths {
  systemDrvPath: string;
  systemOutPath: string;
  wrapperDrvPath: string;
  wrapperOutPath: string;
}

export interface HostDeployDecision {
  drvPath: null | string;
  evalId: null | number;
  ok: boolean;
  reason: null | string;
  toplevel: null | string;
  wrapper: null | string;
  wrapperDrvPath: null | string;
}

export interface NarinfoEntry {
  narHash: string;
  narSize: string;
  references: string[];
  signatures: string[];
  storePath: string;
  url: string;
}

export interface ResolveDeployOptions {
  cacheUrl: string;
  expectedHostsPath: string;
  hosts: readonly string[];
  hydraUrl: string;
  jobsets: readonly string[];
  outputPath?: string;
  project: string;
  repository: string;
  revision: string;
  trustedPublicKeys: readonly string[];
}

interface ParsedPublicKey {
  key: KeyObject;
  name: string;
}

const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const REVISION_RE = /^[0-9a-f]{40}$/i;
const DIGITS_RE = /^\d+$/;
const STORE_PREFIX = "/nix/store/";

const failHost = (
  reason: string,
  evalId: null | number = null,
): HostDeployDecision => ({
  drvPath: null,
  evalId,
  ok: false,
  reason,
  toplevel: null,
  wrapper: null,
  wrapperDrvPath: null,
});

export const normalizeRepository = (raw: string): string => {
  let cleaned = raw.trim();
  while (cleaned.startsWith("/")) cleaned = cleaned.slice(1);
  while (cleaned.endsWith("/")) cleaned = cleaned.slice(0, -1);
  if (cleaned.endsWith(".git")) cleaned = cleaned.slice(0, -4);
  return cleaned;
};

export const parseFlakeRepository = (
  flakeUri: null | string | undefined,
): null | string => {
  if (typeof flakeUri !== "string" || flakeUri === "") return null;

  try {
    const parsed = new URL(flakeUri);
    const repository = normalizeRepository(parsed.pathname);
    return repository === "" ? null : repository;
  } catch {
    return null;
  }
};

export const storeHashPart = (storePath: string): null | string => {
  if (!storePath.startsWith(STORE_PREFIX)) return null;
  const base = path.posix.basename(storePath);
  const dash = base.indexOf("-");
  return dash === 32 ? base.slice(0, 32) : null;
};

export const parsePublicKey = (raw: string): null | ParsedPublicKey => {
  const colon = raw.indexOf(":");
  if (colon <= 0) return null;

  const name = raw.slice(0, colon).trim();
  const encoded = raw.slice(colon + 1).trim();
  if (name === "" || encoded === "") return null;

  try {
    const rawKey = Buffer.from(encoded, "base64");
    if (rawKey.length !== 32) return null;

    const der = Buffer.concat([ED25519_SPKI_PREFIX, rawKey]);
    return {
      key: createPublicKey({ format: "der", key: der, type: "spki" }),
      name,
    };
  } catch {
    return null;
  }
};

export const parseNarinfo = (raw: string): NarinfoEntry | null => {
  const fields = new Map<string, string>();
  const signatures: string[] = [];

  for (const line of raw.split(/\r?\n/)) {
    if (line === "") continue;
    const separator = line.indexOf(": ");
    if (separator <= 0) return null;

    const key = line.slice(0, separator);
    const value = line.slice(separator + 2);

    if (key === "Sig") {
      signatures.push(value);
    } else {
      fields.set(key, value);
    }
  }

  const storePath = fields.get("StorePath");
  const narHash = fields.get("NarHash");
  const narSize = fields.get("NarSize");
  const url = fields.get("URL");

  if (
    storePath === undefined ||
    narHash === undefined ||
    narHash === "" ||
    narSize === undefined ||
    url === undefined ||
    url === "" ||
    !storePath.startsWith(STORE_PREFIX) ||
    !DIGITS_RE.test(narSize)
  ) {
    return null;
  }

  const rawReferences = fields.get("References") ?? "";
  const references = rawReferences
    .split(/\s+/)
    .filter((entry) => entry !== "")
    .map((entry) =>
      entry.startsWith(STORE_PREFIX) ? entry : `${STORE_PREFIX}${entry}`,
    )
    .toSorted(compareCodeUnit);

  return { narHash, narSize, references, signatures, storePath, url };
};

export const narinfoFingerprint = (entry: NarinfoEntry): string =>
  `1;${entry.storePath};${entry.narHash};${entry.narSize};${entry.references.join(",")}`;

export const isNarinfoSignatureValid = (
  entry: NarinfoEntry,
  trustedKeys: readonly ParsedPublicKey[],
): boolean => {
  const message = Buffer.from(narinfoFingerprint(entry), "utf8");

  for (const signatureLine of entry.signatures) {
    const colon = signatureLine.indexOf(":");
    if (colon <= 0) continue;

    const sigName = signatureLine.slice(0, colon);
    const sigBytes = Buffer.from(signatureLine.slice(colon + 1), "base64");
    if (sigBytes.length !== 64) continue;

    for (const candidate of trustedKeys) {
      if (candidate.name !== sigName) continue;
      if (verify(null, message, candidate.key, sigBytes)) return true;
    }
  }

  return false;
};

export const verifySignedClosure = (
  roots: readonly string[],
  narinfos: ReadonlyMap<string, null | string>,
  trustedPublicKeys: readonly string[],
): { checked: number; ok: boolean; reason: null | string } => {
  const parsedKeys = trustedPublicKeys
    .map((entry) => parsePublicKey(entry))
    .filter((entry): entry is ParsedPublicKey => entry !== null);

  if (parsedKeys.length === 0) {
    return {
      checked: 0,
      ok: false,
      reason: "no valid trusted public keys configured",
    };
  }

  const queue = [...roots];
  const visited = new Set<string>();

  while (queue.length > 0) {
    const current = queue.shift();
    if (current === undefined || visited.has(current)) continue;
    visited.add(current);

    const raw = narinfos.get(current);

    if (raw === undefined || raw === null) {
      return {
        checked: visited.size,
        ok: false,
        reason: `missing cached narinfo for ${current}`,
      };
    }

    const entry = parseNarinfo(raw);

    if (entry === null || entry.storePath !== current) {
      return {
        checked: visited.size,
        ok: false,
        reason: `malformed narinfo for ${current}`,
      };
    }

    if (!isNarinfoSignatureValid(entry, parsedKeys)) {
      return {
        checked: visited.size,
        ok: false,
        reason: `invalid or untrusted signature for ${current}`,
      };
    }

    for (const reference of entry.references) {
      if (!visited.has(reference)) queue.push(reference);
    }
  }

  return { checked: visited.size, ok: true, reason: null };
};

const areBuildsEquivalent = (
  left: NormalizedBuild | undefined,
  right: NormalizedBuild | undefined,
): boolean => {
  return left === undefined || right === undefined
    ? left === right
    : left.drvPath === right.drvPath &&
        left.finished === right.finished &&
        left.buildStatus === right.buildStatus &&
        areRecordsEqual(left.outputs, right.outputs);
};

const isExpectedHostValid = (
  expected: ExpectedHostPaths | undefined,
): expected is ExpectedHostPaths =>
  expected !== undefined &&
  expected.systemDrvPath.startsWith(STORE_PREFIX) &&
  expected.systemOutPath.startsWith(STORE_PREFIX) &&
  expected.wrapperDrvPath.startsWith(STORE_PREFIX) &&
  expected.wrapperOutPath.startsWith(STORE_PREFIX);

interface ResolvedHostBuilds {
  error: null | string;
  evalId: number;
  systemBuild: NormalizedBuild | undefined;
  wrapperBuild: NormalizedBuild | undefined;
}

const resolveConsistentHostBuilds = (
  host: string,
  matchingIds: readonly number[],
  indexedByEvaluation: ReadonlyMap<
    number,
    { byJob: Record<string, NormalizedBuild>; conflicts: string[] }
  >,
): ResolvedHostBuilds => {
  const systemJob = `nixos-${host}`;
  const wrapperJob = `deploy-${host}`;
  const canonicalId = matchingIds[0] ?? 0;
  let canonicalSystem: NormalizedBuild | undefined;
  let canonicalWrapper: NormalizedBuild | undefined;

  for (const [index, evaluationId] of matchingIds.entries()) {
    const indexed = indexedByEvaluation.get(evaluationId) ?? {
      byJob: {},
      conflicts: [],
    };

    if (
      indexed.conflicts.includes(systemJob) ||
      indexed.conflicts.includes(wrapperJob)
    ) {
      return {
        error: `conflicting Hydra builds for ${host} in eval ${evaluationId}`,
        evalId: evaluationId,
        systemBuild: undefined,
        wrapperBuild: undefined,
      };
    }

    const currentSystem = indexed.byJob[systemJob];
    const currentWrapper = indexed.byJob[wrapperJob];

    if (index === 0) {
      canonicalSystem = currentSystem;
      canonicalWrapper = currentWrapper;
      continue;
    }

    if (
      !areBuildsEquivalent(canonicalSystem, currentSystem) ||
      !areBuildsEquivalent(canonicalWrapper, currentWrapper)
    ) {
      return {
        error: `ambiguous Hydra evaluations for ${host} (evals ${canonicalId} and ${evaluationId} disagree)`,
        evalId: canonicalId,
        systemBuild: undefined,
        wrapperBuild: undefined,
      };
    }
  }

  return {
    error: null,
    evalId: canonicalId,
    systemBuild: canonicalSystem,
    wrapperBuild: canonicalWrapper,
  };
};

const checkBuildParity = (
  label: string,
  build: NormalizedBuild | undefined,
  expectedDrvPath: string,
  expectedOutPath: string,
): null | string => {
  if (build === undefined) return `missing Hydra job ${label}`;
  if (build.finished !== 1) return `Hydra job ${label} is still pending`;

  if (build.buildStatus !== 0) {
    return `Hydra job ${label} failed (status ${String(build.buildStatus)})`;
  }

  if (build.drvPath !== expectedDrvPath) {
    return `${label} drvPath mismatch (Hydra ${String(build.drvPath)} != checkout ${expectedDrvPath})`;
  }

  if (build.outputs["out"] !== expectedOutPath) {
    return `${label} outPath mismatch (Hydra ${String(build.outputs["out"])} != checkout ${expectedOutPath})`;
  }

  return null;
};

const evaluateHost = (
  host: string,
  matchingIds: readonly number[],
  indexedByEvaluation: ReadonlyMap<
    number,
    { byJob: Record<string, NormalizedBuild>; conflicts: string[] }
  >,
  input: DecideDeployInput,
): HostDeployDecision => {
  const expected = input.expectedByHost[host];

  if (!isExpectedHostValid(expected)) {
    return failHost(`missing or malformed expected flake paths for ${host}`);
  }

  if (matchingIds.length === 0) {
    return failHost(
      `no Hydra eval matching ${input.repository}@${input.revision.slice(0, 12)}`,
    );
  }

  const resolved = resolveConsistentHostBuilds(
    host,
    matchingIds,
    indexedByEvaluation,
  );
  if (resolved.error !== null) return failHost(resolved.error, resolved.evalId);

  const systemIssue = checkBuildParity(
    `nixos-${host}`,
    resolved.systemBuild,
    expected.systemDrvPath,
    expected.systemOutPath,
  );
  if (systemIssue !== null) return failHost(systemIssue, resolved.evalId);

  const wrapperIssue = checkBuildParity(
    `deploy-${host}`,
    resolved.wrapperBuild,
    expected.wrapperDrvPath,
    expected.wrapperOutPath,
  );
  if (wrapperIssue !== null) return failHost(wrapperIssue, resolved.evalId);

  const closure = verifySignedClosure(
    [
      expected.systemOutPath,
      expected.wrapperOutPath,
      expected.systemDrvPath,
      expected.wrapperDrvPath,
    ],
    input.narinfos,
    input.trustedPublicKeys,
  );

  if (!closure.ok) {
    return failHost(
      closure.reason ?? "signed closure verification failed",
      resolved.evalId,
    );
  }

  return {
    drvPath: expected.systemDrvPath,
    evalId: resolved.evalId,
    ok: true,
    reason: null,
    toplevel: expected.systemOutPath,
    wrapper: expected.wrapperOutPath,
    wrapperDrvPath: expected.wrapperDrvPath,
  };
};

// Pure, order- and duplicate-independent CD authorization decision.
export const decideDeploy = (input: DecideDeployInput): DeployRunResult => {
  const normalizedRepository = normalizeRepository(input.repository);
  const normalizedRevision = input.revision.toLowerCase();
  const hostsResult: Record<string, HostDeployDecision> = {};

  if (normalizedRepository === "" || !REVISION_RE.test(normalizedRevision)) {
    for (const host of input.hosts) {
      hostsResult[host] = failHost("malformed repository or revision");
    }

    return {
      hosts: hostsResult,
      repository: normalizedRepository,
      revision: normalizedRevision,
    };
  }

  const matchingIdSet = new Set<number>();

  for (const evaluation of input.evaluations) {
    if (
      parseFlakeRevision(evaluation.flake) === normalizedRevision &&
      parseFlakeRepository(evaluation.flake) === normalizedRepository
    ) {
      matchingIdSet.add(evaluation.id);
    }
  }

  const matchingIds = [...matchingIdSet].toSorted(
    (left, right) => right - left,
  );
  const indexedByEvaluation = new Map<
    number,
    { byJob: Record<string, NormalizedBuild>; conflicts: string[] }
  >();

  for (const evaluationId of matchingIds) {
    indexedByEvaluation.set(
      evaluationId,
      indexBuilds(input.buildsByEvaluation.get(evaluationId) ?? []),
    );
  }

  for (const host of input.hosts) {
    hostsResult[host] = evaluateHost(
      host,
      matchingIds,
      indexedByEvaluation,
      input,
    );
  }

  return {
    hosts: hostsResult,
    repository: normalizedRepository,
    revision: normalizedRevision,
  };
};

const fetchTextOptional = async (url: string): Promise<null | string> => {
  assertHttpUrl(url);

  try {
    const response = await fetch(url, {
      signal: AbortSignal.timeout(15_000),
    });
    return response.ok ? await response.text() : null;
  } catch {
    return null;
  }
};

const isUrlHeadOk = async (url: string): Promise<boolean> => {
  assertHttpUrl(url);

  try {
    const response = await fetch(url, {
      method: "HEAD",
      signal: AbortSignal.timeout(15_000),
    });
    return response.ok;
  } catch {
    return false;
  }
};

export const fetchSignedNarinfoClosure = async (
  cacheUrl: string,
  roots: readonly string[],
): Promise<Map<string, null | string>> => {
  const base = trimTrailingSlash(cacheUrl);
  const narinfos = new Map<string, null | string>();
  const queue = [...roots];

  while (queue.length > 0) {
    const current = queue.shift();
    if (current === undefined || narinfos.has(current)) continue;

    const hashPart = storeHashPart(current);

    if (hashPart === null) {
      narinfos.set(current, null);
      continue;
    }

    const raw = await fetchTextOptional(`${base}/${hashPart}.narinfo`);

    if (raw === null) {
      narinfos.set(current, null);
      continue;
    }

    const parsed = parseNarinfo(raw);

    if (parsed === null || !(await isUrlHeadOk(`${base}/${parsed.url}`))) {
      narinfos.set(current, null);
      continue;
    }

    narinfos.set(current, raw);

    for (const reference of parsed.references) {
      if (!narinfos.has(reference)) queue.push(reference);
    }
  }

  return narinfos;
};

const loadExpectedHosts = (
  filePath: string,
): Record<string, ExpectedHostPaths> => {
  const parsed: unknown = JSON.parse(readFileSync(filePath, "utf8"));

  if (!isRecord(parsed)) {
    throw new Error(`invalid expected-hosts JSON: ${filePath}`);
  }

  return parsed as Record<string, ExpectedHostPaths>;
};

export const resolveDeploy = async (
  options: ResolveDeployOptions,
): Promise<DeployRunResult> => {
  const hydraBase = trimTrailingSlash(options.hydraUrl);
  const expectedByHost = loadExpectedHosts(options.expectedHostsPath);
  const normalizedRepository = normalizeRepository(options.repository);
  const normalizedRevision = options.revision.toLowerCase();
  const evaluations: HydraEvaluation[] = [];

  for (const jobset of options.jobsets) {
    const fetched = await fetchJobsetEvaluations(
      hydraBase,
      options.project,
      jobset,
    );
    evaluations.push(...fetched);
  }

  const buildsByEvaluation = new Map<number, HydraBuild[]>();

  for (const evaluation of evaluations) {
    if (
      parseFlakeRevision(evaluation.flake) !== normalizedRevision ||
      parseFlakeRepository(evaluation.flake) !== normalizedRepository ||
      buildsByEvaluation.has(evaluation.id)
    ) {
      continue;
    }

    buildsByEvaluation.set(
      evaluation.id,
      await fetchEvaluationBuilds(hydraBase, evaluation.id),
    );
  }

  const cacheRoots: string[] = [];

  for (const host of options.hosts) {
    const expected = expectedByHost[host];
    if (!isExpectedHostValid(expected)) continue;

    cacheRoots.push(
      expected.systemOutPath,
      expected.wrapperOutPath,
      expected.systemDrvPath,
      expected.wrapperDrvPath,
    );
  }

  const narinfos = await fetchSignedNarinfoClosure(
    options.cacheUrl,
    cacheRoots,
  );
  const result = decideDeploy({
    buildsByEvaluation,
    evaluations,
    expectedByHost,
    hosts: options.hosts,
    narinfos,
    repository: options.repository,
    revision: options.revision,
    trustedPublicKeys: options.trustedPublicKeys,
  });

  if (options.outputPath !== undefined) {
    writeFileSync(options.outputPath, `${JSON.stringify(result, null, 2)}\n`);
  }

  return result;
};
