// Seerr machine-client settings overlay: pins Radarr, Sonarr and configured
// Jellyfin endpoints in settings.json to their local listeners and injects
// the sops API keys, so Seerr never hits the Authelia gate on *.aset.love.
// Fail-closed: any malformed input or filesystem error leaves the target
// untouched.

import { randomBytes } from "node:crypto";
import {
  lstatSync,
  readFileSync,
  renameSync,
  rmSync,
  type Stats,
  statSync,
  writeFileSync,
} from "node:fs";
import path from "node:path";

import { loadCredentials } from "./credentials.ts";
import { isRecord } from "./guards.ts";

export interface OverlayTargets {
  jellyfin?: Record<string, unknown>;
  radarr: Record<string, unknown>;
  sonarr: Record<string, unknown>;
}

const statOrMissing = (
  statFunction: (filePath: string) => Stats,
  filePath: string,
): null | Stats => {
  try {
    return statFunction(filePath);
  } catch (error) {
    if (isRecord(error) && error["code"] === "ENOENT") return null;
    throw error;
  }
};

const parseTargets = (raw: string): OverlayTargets => {
  const parsed: unknown = JSON.parse(raw);

  if (
    !isRecord(parsed) ||
    !isRecord(parsed["radarr"]) ||
    !isRecord(parsed["sonarr"]) ||
    (parsed["jellyfin"] !== undefined && !isRecord(parsed["jellyfin"]))
  ) {
    throw new Error("refusing invalid overlay targets");
  }

  return {
    ...(isRecord(parsed["jellyfin"]) && { jellyfin: parsed["jellyfin"] }),
    radarr: parsed["radarr"],
    sonarr: parsed["sonarr"],
  };
};

const run = (
  target: string,
  targetsFile: string,
  credentialsDirectory: string,
): void => {
  const lstat = statOrMissing(lstatSync, target);
  // Seerr's setup wizard creates settings.json; until then there is nothing
  // to pin.
  if (lstat === null) return;

  const targetStat = lstat.isSymbolicLink()
    ? statOrMissing(statSync, target)
    : lstat;

  if (targetStat === null) {
    throw new Error(`refusing broken symlink ${target}`);
  }

  if (!targetStat.isFile()) {
    throw new Error(`refusing non-regular target ${target}`);
  }

  const keys = loadCredentials(credentialsDirectory, ["radarr", "sonarr"]);
  const settings: unknown = JSON.parse(readFileSync(target, "utf8"));

  if (!isRecord(settings)) {
    throw new Error("refusing to rewrite invalid JSON object");
  }

  const targets = parseTargets(readFileSync(targetsFile, "utf8"));

  for (const service of ["radarr", "sonarr"] as const) {
    const servers = settings[service];

    if (Array.isArray(servers)) {
      settings[service] = servers.map((server) =>
        isRecord(server)
          ? { ...server, ...targets[service], apiKey: keys[service] ?? "" }
          : server,
      );
    }
  }

  const jellyfinTarget = targets.jellyfin;
  const jellyfin = settings["jellyfin"];

  if (
    isRecord(jellyfinTarget) &&
    isRecord(jellyfin) &&
    typeof jellyfin["ip"] === "string" &&
    jellyfin["ip"] !== ""
  ) {
    settings["jellyfin"] = { ...jellyfin, ...jellyfinTarget };
  }

  // Atomic O_EXCL swap so Seerr never reads a half-written settings.json; the
  // temp file carries the same 0600 mode the final file keeps.
  const temporary = path.join(
    path.dirname(target),
    `.settings.json.${randomBytes(6).toString("hex")}`,
  );

  try {
    writeFileSync(temporary, `${JSON.stringify(settings, null, 2)}\n`, {
      flag: "wx",
      mode: 0o600,
    });
    renameSync(temporary, target);
  } catch (error) {
    try {
      rmSync(temporary, { force: true });
    } catch {
      // best effort: the temp file was never created or is already gone
    }

    throw error;
  }
};

if (import.meta.main) {
  const [target, targetsFile, credentialsDirectory] = process.argv.slice(2);

  if (
    target !== undefined &&
    targetsFile !== undefined &&
    credentialsDirectory !== undefined &&
    process.argv.length === 5
  ) {
    try {
      run(target, targetsFile, credentialsDirectory);
    } catch (error) {
      console.error(
        `seerr-settings-overlay: ${error instanceof Error ? error.message : String(error)}`,
      );
      process.exitCode = 1;
    }
  } else {
    console.error(
      `usage: ${process.argv[1] ?? "seerr-settings-overlay"} <settings.json> <targets.json> <credentials-dir>`,
    );
    process.exitCode = 2;
  }
}
