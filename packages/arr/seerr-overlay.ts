// Seerr machine-client settings overlay: pins Radarr, Sonarr and configured
// Jellyfin endpoints in settings.json to their local listeners and injects
// the sops API keys, so Seerr never hits the Authelia gate on *.aset.love.
// Fail-closed: any malformed input or filesystem error leaves the target
// untouched.

import { lstatSync, readFileSync, type Stats, statSync } from "node:fs";

import { runCli, usage } from "../ts-lib/cli.ts";
import { loadCredentials } from "../ts-lib/credentials.ts";
import { writeFileAtomic } from "../ts-lib/fs.ts";
import { isRecord } from "../ts-lib/guards.ts";
import { stringifyJson } from "../ts-lib/json.ts";
import { fromThrowable, Result } from "../ts-lib/outcome.ts";

export interface OverlayTargets {
  jellyfin?: Record<string, unknown>;
  radarr: Record<string, unknown>;
  sonarr: Record<string, unknown>;
}

const statOrMissing = (
  statFunction: (filePath: string) => Stats,
  filePath: string,
): null | Stats => {
  const stat = fromThrowable(() => statFunction(filePath));
  if (Result.isSuccess(stat)) return stat.success;
  if (isRecord(stat.failure) && stat.failure["code"] === "ENOENT") return null;
  throw stat.failure;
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

  writeFileAtomic(target, stringifyJson(settings), {
    fsync: false,
    mode: 0o600,
  });
};

const main = async (): Promise<void> => {
  const [target, targetsFile, credentialsDirectory] = process.argv.slice(2);

  if (
    target === undefined ||
    targetsFile === undefined ||
    credentialsDirectory === undefined ||
    process.argv.length !== 5
  ) {
    usage(
      `usage: ${process.argv[1] ?? "seerr-settings-overlay"} <settings.json> <targets.json> <credentials-dir>`,
    );
    return;
  }

  await runCli("seerr-settings-overlay", () =>
    run(target, targetsFile, credentialsDirectory),
  );
};

if (import.meta.main) {
  await main();
}
