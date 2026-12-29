// Idempotent declarative reconciler for Digarr REST APIs.
//
// Entry module for digarr-reconcile (node <this file>): loads Nix-generated
// targets JSON and systemd LoadCredential secrets, authenticates as the
// declared proxy-auth admin over loopback, completes first-run setup if
// needed, then converges Lidarr, local llama-cpp AI, Jellyfin listening
// history, and destination targets (Lidarr, Soulseek/slskd, Jellyfin
// playlists). Zero npm dependencies: plain Node 26.

import { readFileSync } from "node:fs";

import { readCredential } from "../ts-lib/credentials.ts";
import { isRecord } from "../ts-lib/guards.ts";
import {
  asTargetRows,
  DigarrHttpClient,
  type DigarrTransport,
  JellyfinHttpLookup,
  type JellyfinIdentity,
  type JellyfinLookup,
  waitUntil,
} from "./client.ts";
import {
  type DesiredTarget,
  diffSettings,
  diffTarget,
  type DigarrTargets,
  parseTargets,
} from "./merge.ts";

export interface ReconcileCredentials {
  jellyfinApiKey?: string;
  lidarrApiKey?: string;
  slskdApiKey?: string;
}

export interface ReconcileDependencies {
  credentials: ReconcileCredentials;
  digarr: DigarrTransport;
  jellyfin?: JellyfinLookup;
  waitDeadlineSec?: number;
}

const buildDesiredSettings = (
  targets: DigarrTargets,
  credentials: ReconcileCredentials,
  jellyfinIdentity?: JellyfinIdentity,
): {
  desired: Record<string, unknown>;
  preferences: Record<string, unknown>;
  secrets: Record<string, string>;
} => {
  const desired: Record<string, unknown> = {};
  const preferences: Record<string, unknown> = {};
  const secrets: Record<string, string> = {};

  if (targets.lidarr !== undefined) {
    desired["lidarrUrl"] = targets.lidarr.url;

    if (credentials.lidarrApiKey !== undefined) {
      secrets["lidarrApiKey"] = credentials.lidarrApiKey;
    }

    if (targets.lidarr.publicUrl !== undefined) {
      preferences["lidarrPublicUrl"] = targets.lidarr.publicUrl;
    }
  }

  if (targets.ai !== undefined) {
    desired["aiProvider"] = targets.ai.provider;
    desired["aiBaseUrl"] = targets.ai.baseUrl;
    desired["aiModel"] = targets.ai.model;
  }

  if (jellyfinIdentity !== undefined && targets.jellyfin !== undefined) {
    desired["jellyfinUrl"] = targets.jellyfin.url;
    desired["jellyfinUserId"] = jellyfinIdentity.userId;
    desired["jellyfinLibraryId"] = jellyfinIdentity.libraryId;

    if (credentials.jellyfinApiKey !== undefined) {
      secrets["jellyfinApiKey"] = credentials.jellyfinApiKey;
    }
  }

  return { desired, preferences, secrets };
};

const ensureSetupComplete = async (
  digarr: DigarrTransport,
  targets: DigarrTargets,
  credentials: ReconcileCredentials,
): Promise<number> => {
  const status = await digarr.req("GET", "/api/v1/setup/status");

  if (isRecord(status) && status["setupComplete"] === true) {
    return 0;
  }

  const payload: Record<string, unknown> = {};

  if (targets.ai !== undefined) {
    payload["aiProvider"] = targets.ai.provider;
    payload["aiBaseUrl"] = targets.ai.baseUrl;
    payload["aiModel"] = targets.ai.model;
  }

  if (targets.lidarr !== undefined && credentials.lidarrApiKey !== undefined) {
    payload["lidarrUrl"] = targets.lidarr.url;
    payload["lidarrApiKey"] = credentials.lidarrApiKey;
  }

  await digarr.req("POST", "/api/v1/setup/complete", payload);
  return 1;
};

const upsertTarget = async (
  digarr: DigarrTransport,
  existing: ReturnType<typeof asTargetRows>,
  desired: DesiredTarget,
  callerUserId?: number,
): Promise<{ changed: number; id: number }> => {
  const diff = diffTarget(existing, desired, callerUserId);

  if (diff.action === "create") {
    const created = await digarr.req("POST", "/api/v1/targets", diff.payload);

    if (!isRecord(created) || typeof created["id"] !== "number") {
      throw new Error(`failed to create Digarr target ${desired.name}`);
    }

    return { changed: 1, id: created["id"] };
  }

  if (diff.existingId === undefined) {
    throw new Error(`missing target id for ${desired.name}`);
  }

  if (diff.action === "update") {
    await digarr.req(
      "PATCH",
      `/api/v1/targets/${String(diff.existingId)}`,
      diff.payload,
    );
  }

  return { changed: diff.drifted ? 1 : 0, id: diff.existingId };
};

const reconcileTargets = async (
  digarr: DigarrTransport,
  targets: DigarrTargets,
  credentials: ReconcileCredentials,
  callerUserId?: number,
  jellyfinIdentity?: JellyfinIdentity,
): Promise<number> => {
  const existing = asTargetRows(await digarr.req("GET", "/api/v1/targets"));
  let changes = 0;
  let lidarrTargetId: number | undefined;

  if (targets.lidarr !== undefined) {
    const result = await upsertTarget(
      digarr,
      existing,
      {
        config: { useServerConnection: true },
        name: "Lidarr",
        secretKeys: [],
        type: "lidarr",
      },
      callerUserId,
    );

    changes += result.changed;
    lidarrTargetId = result.id;
  }

  if (targets.slskd !== undefined && credentials.slskdApiKey !== undefined) {
    const config: Record<string, unknown> = {
      apiKey: credentials.slskdApiKey,
      url: targets.slskd.url,
      ...(lidarrTargetId !== undefined &&
        targets.slskd.lidarrDownloadPath !== undefined && {
          lidarrDownloadPath: targets.slskd.lidarrDownloadPath,
          lidarrTargetId,
        }),
    };

    const result = await upsertTarget(
      digarr,
      existing,
      {
        config,
        name: "Soulseek (slskd)",
        secretKeys: ["apiKey"],
        type: "slskd",
      },
      callerUserId,
    );

    changes += result.changed;
  }

  if (
    jellyfinIdentity !== undefined &&
    targets.jellyfin !== undefined &&
    credentials.jellyfinApiKey !== undefined
  ) {
    const result = await upsertTarget(
      digarr,
      existing,
      {
        config: {
          apiKey: credentials.jellyfinApiKey,
          url: targets.jellyfin.url,
          userId: jellyfinIdentity.userId,
        },
        name: "Jellyfin",
        secretKeys: ["apiKey"],
        type: "jellyfin-playlist",
      },
      callerUserId,
    );

    changes += result.changed;
  }

  return changes;
};

export const reconcile = async (
  targets: DigarrTargets,
  dependencies: ReconcileDependencies,
): Promise<{ changes: number }> => {
  const { credentials, digarr, jellyfin } = dependencies;
  const deadlineSec = dependencies.waitDeadlineSec ?? 120;
  await waitUntil("digarr /health", () => digarr.getHealth(), deadlineSec);
  const auth = await digarr.authenticate();

  if (!auth.isAdmin) {
    throw new Error(`Digarr proxy user ${targets.proxyUser} is not an admin`);
  }

  let jellyfinIdentity: JellyfinIdentity | undefined;

  if (jellyfin !== undefined && targets.jellyfin !== undefined) {
    const jfTarget = targets.jellyfin;
    jellyfinIdentity = await waitUntil(
      `jellyfin user ${jfTarget.username}`,
      () => jellyfin.resolve(jfTarget.username, jfTarget.libraryName),
      deadlineSec,
    );
  }

  let changes = await ensureSetupComplete(digarr, targets, credentials);
  const currentSettings = await digarr.req("GET", "/api/v1/settings");

  if (!isRecord(currentSettings)) {
    throw new TypeError("Digarr /api/v1/settings returned non-object payload");
  }

  const { desired, preferences, secrets } = buildDesiredSettings(
    targets,
    credentials,
    jellyfinIdentity,
  );

  const settingsDiff = diffSettings(
    currentSettings,
    desired,
    secrets,
    preferences,
  );

  if (Object.keys(settingsDiff.patch).length > 0) {
    await digarr.req("PATCH", "/api/v1/settings", settingsDiff.patch);
  }

  if (settingsDiff.drifted) changes += 1;

  changes += await reconcileTargets(
    digarr,
    targets,
    credentials,
    auth.userId,
    jellyfinIdentity,
  );
  return { changes };
};

export const main = async (): Promise<void> => {
  const [targetsPath, credentialsDirectory] = process.argv.slice(2);

  if (
    targetsPath === undefined ||
    credentialsDirectory === undefined ||
    process.argv.length !== 4
  ) {
    console.error(
      `usage: ${process.argv[1] ?? "digarr-reconcile"} <targets.json> <credentials-dir>`,
    );
    process.exitCode = 2;
    return;
  }

  const parsed: unknown = JSON.parse(readFileSync(targetsPath, "utf8"));
  const targets = parseTargets(parsed);

  const credentials: ReconcileCredentials = {
    ...(targets.jellyfin !== undefined && {
      jellyfinApiKey: readCredential(
        credentialsDirectory,
        targets.jellyfin.apiKeyCredential,
      ),
    }),
    ...(targets.lidarr !== undefined && {
      lidarrApiKey: readCredential(
        credentialsDirectory,
        targets.lidarr.apiKeyCredential,
      ),
    }),
    ...(targets.slskd !== undefined && {
      slskdApiKey: readCredential(
        credentialsDirectory,
        targets.slskd.apiKeyCredential,
      ),
    }),
  };

  const digarr = new DigarrHttpClient(
    targets.baseUrl,
    targets.allowedOrigin,
    targets.proxyUser,
  );

  const jellyfin =
    targets.jellyfin === undefined || credentials.jellyfinApiKey === undefined
      ? undefined
      : new JellyfinHttpLookup(
          targets.jellyfin.url,
          credentials.jellyfinApiKey,
        );

  const { changes } = await reconcile(targets, {
    credentials,
    digarr,
    ...(jellyfin !== undefined && { jellyfin }),
  });

  console.log(`digarr-reconcile: done (changes=${String(changes)})`);
};

if (import.meta.main) {
  await main();
}
