// Resource-level idempotent reconcilers for Jellyfin v12.4 REST APIs.

import type { Client } from "./client.ts";

import { readCredential } from "../ts-lib/credentials.ts";
import { asRecords, isRecord } from "../ts-lib/guards.ts";
import { computeRecordPatch } from "../ts-lib/json.ts";
import {
  HttpUrlString,
  NonEmptyString,
  RecordUnknown,
  Schema,
} from "../ts-lib/schema.ts";
import { diffMediaPaths, isSameGuidSet, normalizeMediaPath } from "./merge.ts";

const optionalRecord = Schema.optionalKey(RecordUnknown);
const optionalString = Schema.optionalKey(Schema.String);

const Library = Schema.Struct({
  collectionType: optionalString,
  name: NonEmptyString,
  options: optionalRecord,
  paths: Schema.Array(Schema.String),
});

const Plugin = Schema.Struct({
  configuration: optionalRecord,
  name: NonEmptyString,
  repositoryUrl: optionalString,
  version: optionalString,
});

const User = Schema.Struct({
  configuration: optionalRecord,
  enabledLibraries: Schema.optionalKey(Schema.Array(Schema.String)),
  name: NonEmptyString,
  passwordCredential: optionalString,
  passwordKey: optionalString,
  policy: optionalRecord,
});

export const Targets = Schema.Struct({
  baseUrl: HttpUrlString,
  branding: optionalRecord,
  encoding: optionalRecord,
  libraries: Schema.optionalKey(Schema.Array(Library)),
  plugins: Schema.optionalKey(Schema.Array(Plugin)),
  pruneLibraries: Schema.optionalKey(Schema.Boolean),
  system: optionalRecord,
  users: Schema.optionalKey(Schema.Array(User)),
});

export type LibraryTarget = typeof Library.Type;
export type PluginTarget = typeof Plugin.Type;
export type Targets = typeof Targets.Type;
export type UserTarget = typeof User.Type;

const BRANDING_KEYS = new Set([
  "CustomCss",
  "LoginDisclaimer",
  "SplashscreenEnabled",
]);

const isSameName = (left: unknown, right: string): boolean =>
  typeof left === "string" && left.toLowerCase() === right.toLowerCase();

const findNamed = (
  items: readonly Record<string, unknown>[],
  name: string,
): Record<string, unknown> | undefined =>
  items.find((entry) => isSameName(entry["Name"], name));

const stringValue = (value: unknown, fallback: string): string =>
  typeof value === "string" ? value : fallback;

const hasEntries = (
  value: Record<string, unknown> | undefined,
): value is Record<string, unknown> =>
  value !== undefined && Object.keys(value).length > 0;

const withQuery = (
  endpoint: string,
  parameters: Record<string, string | undefined>,
): string => {
  const query = new URLSearchParams();

  for (const [key, value] of Object.entries(parameters)) {
    if (value !== undefined) query.set(key, value);
  }

  return query.size > 0 ? `${endpoint}?${query.toString()}` : endpoint;
};

const readBootstrapAdmin = (
  targets: Targets,
  credentialsDirectory: string,
): undefined | { name: string; password: string } => {
  const admin = targets.users?.find(
    (user) =>
      user.policy?.["IsAdministrator"] === true &&
      user.passwordCredential !== undefined,
  );

  if (admin?.passwordCredential === undefined) return undefined;

  return {
    name: admin.name,
    password: readCredential(
      credentialsDirectory,
      admin.passwordCredential,
      admin.passwordKey === undefined ? {} : { keyName: admin.passwordKey },
    ),
  };
};

// Shared effect boundary: compute a partial patch and POST only on drift.
const postRecordPatch = async (
  client: Client,
  postEndpoint: string,
  current: Record<string, unknown>,
  desired: Record<string, unknown>,
): Promise<number> => {
  const { drifted, merged } = computeRecordPatch(current, desired);
  if (!drifted) return 0;

  await client.req("POST", postEndpoint, { payload: merged });
  return 1;
};

const fetchRecord = async (
  client: Client,
  endpoint: string,
): Promise<Record<string, unknown>> => {
  const body = await client.req("GET", endpoint);
  if (!isRecord(body)) throw new Error(`invalid ${endpoint} body`);
  return body;
};

export const completeStartupWizard = async (
  client: Client,
  targets: Targets,
  credentialsDirectory: string,
): Promise<void> => {
  const admin = readBootstrapAdmin(targets, credentialsDirectory);

  if (admin === undefined) {
    throw new Error(
      "Jellyfin startup wizard is incomplete and no admin user with passwordCredential is configured",
    );
  }

  const system = targets.system ?? {};
  await client.req("POST", "Startup/Configuration", {
    authenticated: false,
    payload: {
      MetadataCountryCode: stringValue(system["MetadataCountryCode"], "US"),
      PreferredMetadataLanguage: stringValue(
        system["PreferredMetadataLanguage"],
        "en",
      ),
      ServerName: stringValue(system["ServerName"], "Jellyfin"),
      UICulture: stringValue(system["UICulture"], "en-US"),
    },
  });
  await client.req("GET", "Startup/User", { authenticated: false });
  await client.req("POST", "Startup/User", {
    authenticated: false,
    payload: { Name: admin.name, Password: admin.password },
  });
  await client.req("POST", "Startup/RemoteAccess", {
    authenticated: false,
    payload: { EnableAutomaticPortMapping: false, EnableRemoteAccess: true },
  });
  await client.req("POST", "Startup/Complete", { authenticated: false });
};

export const canAuthenticateAdminFallback = async (
  client: Client,
  targets: Targets,
  credentialsDirectory: string,
): Promise<boolean> => {
  const admin = readBootstrapAdmin(targets, credentialsDirectory);
  if (admin === undefined) return false;

  const response = await client.req("POST", "Users/AuthenticateByName", {
    authenticated: false,
    payload: { Pw: admin.password, Username: admin.name },
  });

  if (!isRecord(response) || typeof response["AccessToken"] !== "string") {
    throw new Error("Users/AuthenticateByName returned no AccessToken");
  }

  client.setToken(response["AccessToken"]);
  return true;
};

export const reconcileSystem = async (
  client: Client,
  desired: Record<string, unknown> | undefined,
): Promise<{ changed: number; needsRestart: boolean }> => {
  if (!hasEntries(desired)) return { changed: 0, needsRestart: false };

  const current = await fetchRecord(client, "System/Configuration");

  const changed = await postRecordPatch(
    client,
    "System/Configuration",
    current,
    desired,
  );

  const isMetricsToggled =
    changed > 0 &&
    desired["EnableMetrics"] !== undefined &&
    current["EnableMetrics"] !== desired["EnableMetrics"];

  return { changed, needsRestart: isMetricsToggled };
};

export const reconcileEncoding = async (
  client: Client,
  desired: Record<string, unknown> | undefined,
): Promise<number> => {
  if (!hasEntries(desired)) return 0;

  const current = await fetchRecord(client, "System/Configuration/encoding");
  return postRecordPatch(
    client,
    "System/Configuration/encoding",
    current,
    desired,
  );
};

export const reconcileBranding = async (
  client: Client,
  desired: Record<string, unknown> | undefined,
): Promise<number> => {
  if (!hasEntries(desired)) return 0;

  for (const key of Object.keys(desired)) {
    if (!BRANDING_KEYS.has(key)) {
      throw new Error(`unknown branding option: ${key}`);
    }
  }

  const raw = await fetchRecord(client, "Branding/Configuration");

  const current: Record<string, unknown> = {
    CustomCss: stringValue(raw["CustomCss"], ""),
    LoginDisclaimer: stringValue(raw["LoginDisclaimer"], ""),
    SplashscreenEnabled: raw["SplashscreenEnabled"] === true,
  };

  return postRecordPatch(
    client,
    "System/Configuration/Branding",
    current,
    desired,
  );
};

const folderPaths = (folder: Record<string, unknown>): string[] => {
  if (Array.isArray(folder["Locations"])) {
    return folder["Locations"].filter(
      (entry): entry is string => typeof entry === "string",
    );
  }

  const options = folder["LibraryOptions"];

  return isRecord(options) && Array.isArray(options["PathInfos"])
    ? options["PathInfos"]
        .filter((item) => isRecord(item) && typeof item["Path"] === "string")
        .map((item) => String(item["Path"]))
    : [];
};

const syncLibraryPaths = async (
  client: Client,
  folderName: string,
  currentPaths: readonly string[],
  desiredPaths: readonly string[],
): Promise<number> => {
  const { toAdd, toRemove } = diffMediaPaths(currentPaths, desiredPaths);

  for (const desiredPath of toAdd) {
    await client.req(
      "POST",
      withQuery("Library/VirtualFolders/Paths", { refreshLibrary: "false" }),
      {
        payload: {
          Name: folderName,
          PathInfo: { Path: desiredPath },
        },
      },
    );
  }

  for (const existingPath of toRemove) {
    await client.req(
      "DELETE",
      withQuery("Library/VirtualFolders/Paths", {
        name: folderName,
        path: existingPath,
        refreshLibrary: "false",
      }),
    );
  }

  return toAdd.length + toRemove.length;
};

const createLibrary = async (
  client: Client,
  library: LibraryTarget,
): Promise<void> => {
  const endpoint = withQuery("Library/VirtualFolders", {
    collectionType: library.collectionType,
    name: library.name,
    refreshLibrary: "false",
  });

  const libraryOptions: Record<string, unknown> = {
    ...library.options,
    PathInfos: library.paths.map((mediaPath) => ({
      Path: normalizeMediaPath(mediaPath),
    })),
  };

  await client.req("POST", endpoint, {
    payload: { LibraryOptions: libraryOptions },
  });
};

const updateLibraryOptions = async (
  client: Client,
  folder: Record<string, unknown>,
  desiredOptions: Record<string, unknown> | undefined,
): Promise<number> => {
  if (!hasEntries(desiredOptions)) return 0;

  const itemId = folder["ItemId"];
  const currentOptions = folder["LibraryOptions"];
  if (typeof itemId !== "string" || !isRecord(currentOptions)) return 0;

  const optionsWithoutPaths = Object.fromEntries(
    Object.entries(desiredOptions).filter(([key]) => key !== "PathInfos"),
  );

  const { drifted, merged } = computeRecordPatch(
    currentOptions,
    optionsWithoutPaths,
  );

  if (!drifted) return 0;

  await client.req("POST", "Library/VirtualFolders/LibraryOptions", {
    payload: { Id: itemId, LibraryOptions: merged },
  });
  return 1;
};

const reconcileSingleLibrary = async (
  client: Client,
  folders: Record<string, unknown>[],
  library: LibraryTarget,
): Promise<{ changes: number; folders: Record<string, unknown>[] }> => {
  let currentFolders = folders;
  let existing = findNamed(currentFolders, library.name);
  let changes = 0;

  if (existing === undefined) {
    await createLibrary(client, library);
    changes += 1;
  } else {
    changes += await syncLibraryPaths(
      client,
      stringValue(existing["Name"], library.name),
      folderPaths(existing),
      library.paths,
    );
  }

  if (changes > 0) {
    currentFolders = asRecords(
      await client.req("GET", "Library/VirtualFolders"),
    );
    existing = findNamed(currentFolders, library.name);
  }

  if (existing !== undefined) {
    changes += await updateLibraryOptions(client, existing, library.options);
  }

  return { changes, folders: currentFolders };
};

export const reconcileLibraries = async (
  client: Client,
  libraries: readonly LibraryTarget[] | undefined,
  shouldPrune = false,
): Promise<number> => {
  if (libraries === undefined) return 0;

  let folders = asRecords(await client.req("GET", "Library/VirtualFolders"));
  let changes = 0;

  for (const library of libraries) {
    const step = await reconcileSingleLibrary(client, folders, library);
    changes += step.changes;
    folders = step.folders;
  }

  if (!shouldPrune) return changes;

  for (const folder of folders) {
    const name = folder["Name"];

    if (
      typeof name !== "string" ||
      libraries.some((library) => isSameName(name, library.name))
    ) {
      continue;
    }

    await client.req(
      "DELETE",
      withQuery("Library/VirtualFolders", { name, refreshLibrary: "false" }),
    );
    changes += 1;
  }

  return changes;
};

const resolveFolderIds = (
  enabledLibraries: readonly string[],
  folders: readonly Record<string, unknown>[],
): string[] =>
  enabledLibraries.map((libraryName) => {
    const folder = findNamed(folders, libraryName);

    if (folder === undefined || typeof folder["ItemId"] !== "string") {
      throw new Error(`unknown library in enabledLibraries: ${libraryName}`);
    }

    return folder["ItemId"];
  });

const ensureUser = async (
  client: Client,
  knownUsers: Record<string, unknown>[],
  target: UserTarget,
  credentialsDirectory: string,
): Promise<{ created: boolean; user: Record<string, unknown> }> => {
  const existing = findNamed(knownUsers, target.name);
  if (existing !== undefined) return { created: false, user: existing };

  if (target.passwordCredential === undefined) {
    throw new Error(
      `user ${target.name} does not exist and has no passwordCredential`,
    );
  }

  const password = readCredential(
    credentialsDirectory,
    target.passwordCredential,
    target.passwordKey === undefined ? {} : { keyName: target.passwordKey },
  );

  const created = await client.req("POST", "Users/New", {
    payload: { Name: target.name, Password: password },
  });

  if (!isRecord(created)) {
    throw new Error(`Users/New failed for ${target.name}`);
  }

  knownUsers.push(created);
  return { created: true, user: created };
};

const buildDesiredPolicy = (
  currentPolicy: Record<string, unknown>,
  target: UserTarget,
  folders: readonly Record<string, unknown>[],
): Record<string, unknown> => {
  if (target.enabledLibraries === undefined) return { ...target.policy };

  const resolvedIds = resolveFolderIds(target.enabledLibraries, folders);

  const currentFolders = Array.isArray(currentPolicy["EnabledFolders"])
    ? currentPolicy["EnabledFolders"]
    : [];

  // Preserve Jellyfin's stored GUID casing/ordering when the sets match so
  // dashed vs undashed or reordered folder lists do not trigger spurious POSTs.
  const enabledFolders = isSameGuidSet(currentFolders, resolvedIds)
    ? currentFolders
    : resolvedIds;

  return {
    ...target.policy,
    EnableAllFolders: false,
    EnabledFolders: enabledFolders,
  };
};

export const reconcileUsers = async (
  client: Client,
  users: readonly UserTarget[] | undefined,
  credentialsDirectory: string,
): Promise<number> => {
  if (users === undefined || users.length === 0) return 0;

  const knownUsers = asRecords(await client.req("GET", "Users"));

  const needsFolders = users.some(
    (user) => user.enabledLibraries !== undefined,
  );

  const folders = needsFolders
    ? asRecords(await client.req("GET", "Library/VirtualFolders"))
    : [];

  let changes = 0;

  for (const target of users) {
    const { created, user } = await ensureUser(
      client,
      knownUsers,
      target,
      credentialsDirectory,
    );

    if (created) changes += 1;

    const userId = user["Id"];

    if (typeof userId !== "string") {
      throw new TypeError(`user ${target.name} missing Id`);
    }

    if (isRecord(user["Policy"])) {
      const desiredPolicy = buildDesiredPolicy(user["Policy"], target, folders);

      if (hasEntries(desiredPolicy)) {
        changes += await postRecordPatch(
          client,
          `Users/${encodeURIComponent(userId)}/Policy`,
          user["Policy"],
          desiredPolicy,
        );
      }
    }

    if (!isRecord(user["Configuration"]) || !hasEntries(target.configuration)) {
      continue;
    }

    changes += await postRecordPatch(
      client,
      withQuery("Users/Configuration", { userId }),
      user["Configuration"],
      target.configuration,
    );
  }

  return changes;
};

export const installMissingPlugins = async (
  client: Client,
  plugins: readonly PluginTarget[] | undefined,
): Promise<number> => {
  if (plugins === undefined || plugins.length === 0) return 0;

  const installed = asRecords(await client.req("GET", "Plugins"));
  let installedCount = 0;

  for (const plugin of plugins) {
    if (findNamed(installed, plugin.name) !== undefined) continue;

    await client.req(
      "POST",
      withQuery(`Packages/Installed/${encodeURIComponent(plugin.name)}`, {
        repositoryUrl: plugin.repositoryUrl,
        version: plugin.version,
      }),
    );
    installedCount += 1;
  }

  return installedCount;
};

export const reconcilePluginConfigs = async (
  client: Client,
  plugins: readonly PluginTarget[] | undefined,
): Promise<number> => {
  if (plugins === undefined || plugins.length === 0) return 0;

  const configurable = plugins.filter((plugin) =>
    hasEntries(plugin.configuration),
  );

  if (configurable.length === 0) return 0;

  const installed = asRecords(await client.req("GET", "Plugins"));
  let changes = 0;

  for (const plugin of configurable) {
    const match = findNamed(installed, plugin.name);

    if (match === undefined || typeof match["Id"] !== "string") {
      throw new Error(`plugin not loaded after install: ${plugin.name}`);
    }

    const endpoint = `Plugins/${encodeURIComponent(match["Id"])}/Configuration`;
    const current = await fetchRecord(client, endpoint);
    changes += await postRecordPatch(
      client,
      endpoint,
      current,
      plugin.configuration ?? {},
    );
  }

  return changes;
};
