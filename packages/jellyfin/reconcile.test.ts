import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";

import { isRecord } from "../ts-lib/guards.ts";
import { withCleanup } from "../ts-lib/outcome.ts";
import { decodeJson } from "../ts-lib/schema.ts";
import {
  type Client,
  JellyfinClient,
  type RequestOptions,
  waitRestartComplete,
} from "./client.ts";
import {
  installMissingPlugins,
  reconcileBranding,
  reconcileEncoding,
  reconcileLibraries,
  reconcilePluginConfigs,
  reconcileSystem,
  reconcileUsers,
  Targets,
} from "./resources.ts";

test("targets preserve empty library restrictions and reject malformed paths", () => {
  const targets = {
    baseUrl: "http://localhost:8096",
    libraries: [{ name: "Movies", paths: ["/media"] }],
    users: [{ enabledLibraries: [], name: "viewer" }],
  };

  assert.deepEqual(decodeJson(Targets, JSON.stringify(targets)), targets);
  assert.throws(() =>
    decodeJson(
      Targets,
      JSON.stringify({
        ...targets,
        libraries: [{ name: "Movies", paths: "/media" }],
      }),
    ),
  );
});

test("public requests omit the token even after authentication", async (t) => {
  const headers: (null | string)[] = [];
  t.mock.method(
    globalThis,
    "fetch",
    async (_url: string, init: RequestInit) => {
      headers.push(new Headers(init.headers).get("Authorization"));
      return new Response(null, { status: 204 });
    },
  );
  const client = new JellyfinClient("http://localhost:8096/", "");
  assert.equal(await client.req("GET", "/System/Configuration"), undefined);
  client.setToken("fixture");
  await client.req("GET", "System/Info/Public", { authenticated: false });
  await client.req("GET", "System/Configuration");

  const identity =
    'MediaBrowser Client="jellyfin-reconcile", Device="nixos", DeviceId="jellyfin-reconcile", Version="1.0.0"';

  assert.deepEqual(headers, [null, identity, `${identity}, Token="fixture"`]);
});

interface MockState {
  branding: Record<string, unknown>;
  encoding: Record<string, unknown>;
  folders: Record<string, unknown>[];
  pluginConfigs: Record<string, Record<string, unknown>>;
  plugins: Record<string, unknown>[];
  system: Record<string, unknown>;
  users: Record<string, unknown>[];
}

const handleGet = (state: MockState, endpoint: string): unknown => {
  const staticMap: Record<string, unknown> = {
    "Branding/Configuration": state.branding,
    "Library/VirtualFolders": state.folders,
    Plugins: state.plugins,
    "System/Configuration": state.system,
    "System/Configuration/encoding": state.encoding,
    Users: state.users,
  };

  if (Object.hasOwn(staticMap, endpoint)) {
    return structuredClone(staticMap[endpoint]);
  }

  const pluginMatch = /^Plugins\/([^/]+)\/Configuration$/.exec(endpoint);

  if (pluginMatch?.[1] !== undefined) {
    return structuredClone(state.pluginConfigs[pluginMatch[1]]);
  }

  throw new Error(`unexpected GET ${endpoint}`);
};

const addMockFolder = (
  state: MockState,
  endpoint: string,
  payload: unknown,
): void => {
  const parameters = new URLSearchParams(endpoint.split("?", 2)[1]);
  const name = parameters.get("name") ?? "";

  const options =
    isRecord(payload) && isRecord(payload["LibraryOptions"])
      ? structuredClone(payload["LibraryOptions"])
      : {};

  const pathInfos = Array.isArray(options["PathInfos"])
    ? options["PathInfos"]
    : [];

  const locations = pathInfos
    .filter((item) => isRecord(item) && typeof item["Path"] === "string")
    .map((item) => String(item["Path"]));

  state.folders.push({
    CollectionType: parameters.get("collectionType") ?? undefined,
    ItemId: `lib-${name.toLowerCase()}`,
    LibraryOptions: options,
    Locations: locations,
    Name: name,
  });
};

const addMockFolderPath = (
  state: MockState,
  payload: Record<string, unknown>,
): void => {
  const folder = state.folders.find(
    (entry) => entry["Name"] === payload["Name"],
  );

  const pathInfo = payload["PathInfo"];

  if (
    folder === undefined ||
    !isRecord(pathInfo) ||
    typeof pathInfo["Path"] !== "string"
  ) {
    return;
  }

  const locations = Array.isArray(folder["Locations"])
    ? (folder["Locations"] as string[])
    : [];

  locations.push(pathInfo["Path"]);
  folder["Locations"] = locations;
};

const didHandleLibraryPost = (
  state: MockState,
  endpoint: string,
  payload: unknown,
): boolean => {
  if (endpoint.startsWith("Library/VirtualFolders?")) {
    addMockFolder(state, endpoint, payload);
    return true;
  }

  if (
    endpoint.startsWith("Library/VirtualFolders/Paths") &&
    isRecord(payload)
  ) {
    addMockFolderPath(state, payload);
    return true;
  }

  if (
    endpoint === "Library/VirtualFolders/LibraryOptions" &&
    isRecord(payload)
  ) {
    const folder = state.folders.find(
      (entry) => entry["ItemId"] === payload["Id"],
    );

    if (folder !== undefined && isRecord(payload["LibraryOptions"])) {
      folder["LibraryOptions"] = structuredClone(payload["LibraryOptions"]);
    }

    return true;
  }

  return false;
};

const handleUserAndPluginPost = (
  state: MockState,
  endpoint: string,
  payload: unknown,
): { handled: boolean; result?: unknown } => {
  if (endpoint === "Users/New" && isRecord(payload)) {
    const created = {
      Configuration: { SubtitleLanguagePreference: "" },
      Id: `user-${String(payload["Name"])}`,
      Name: payload["Name"],
      Policy: {
        EnableAllFolders: true,
        EnabledFolders: [],
        IsAdministrator: false,
      },
    };

    state.users.push(created);
    return { handled: true, result: structuredClone(created) };
  }

  const policyMatch = /^Users\/([^/]+)\/Policy$/.exec(endpoint);

  if (policyMatch?.[1] !== undefined && isRecord(payload)) {
    const user = state.users.find((entry) => entry["Id"] === policyMatch[1]);
    if (user !== undefined) user["Policy"] = structuredClone(payload);
    return { handled: true };
  }

  if (endpoint.startsWith("Users/Configuration?") && isRecord(payload)) {
    const userId = new URLSearchParams(endpoint.split("?", 2)[1]).get("userId");
    const user = state.users.find((entry) => entry["Id"] === userId);
    if (user !== undefined) user["Configuration"] = structuredClone(payload);
    return { handled: true };
  }

  const installMatch = /^Packages\/Installed\/([^?]+)/.exec(endpoint);

  if (installMatch?.[1] !== undefined) {
    const name = decodeURIComponent(installMatch[1]);
    const id = `plugin-${name.toLowerCase()}`;
    state.plugins.push({ Id: id, Name: name });
    state.pluginConfigs[id] = { Enabled: false };
    return { handled: true };
  }

  const pluginConfigMatch = /^Plugins\/([^/]+)\/Configuration$/.exec(endpoint);

  if (pluginConfigMatch?.[1] !== undefined && isRecord(payload)) {
    state.pluginConfigs[pluginConfigMatch[1]] = structuredClone(payload);
    return { handled: true };
  }

  return { handled: false };
};

const handlePost = (
  state: MockState,
  endpoint: string,
  payload: unknown,
): unknown => {
  if (endpoint === "System/Configuration" && isRecord(payload)) {
    state.system = structuredClone(payload);
    return undefined;
  }

  if (endpoint === "System/Configuration/encoding" && isRecord(payload)) {
    state.encoding = structuredClone(payload);
    return undefined;
  }

  if (endpoint === "System/Configuration/Branding" && isRecord(payload)) {
    state.branding = structuredClone(payload);
    return undefined;
  }

  if (didHandleLibraryPost(state, endpoint, payload)) return undefined;

  const userOrPlugin = handleUserAndPluginPost(state, endpoint, payload);
  if (userOrPlugin.handled) return userOrPlugin.result;

  throw new Error(`unexpected POST ${endpoint}`);
};

const handleDelete = (state: MockState, endpoint: string): undefined => {
  if (endpoint.startsWith("Library/VirtualFolders/Paths?")) {
    const parameters = new URLSearchParams(endpoint.split("?", 2)[1]);

    const folder = state.folders.find(
      (entry) => entry["Name"] === parameters.get("name"),
    );

    if (folder !== undefined && Array.isArray(folder["Locations"])) {
      folder["Locations"] = folder["Locations"].filter(
        (entry) => entry !== parameters.get("path"),
      );
    }

    return;
  }

  if (endpoint.startsWith("Library/VirtualFolders?")) {
    const name = new URLSearchParams(endpoint.split("?", 2)[1]).get("name");
    state.folders = state.folders.filter((entry) => entry["Name"] !== name);
    return;
  }

  throw new Error(`unexpected DELETE ${endpoint}`);
};

const createMockClient = (state: MockState): Client => ({
  async health(): Promise<string> {
    return "Healthy";
  },
  async req(
    method: string,
    endpoint: string,
    options?: RequestOptions,
  ): Promise<unknown> {
    if (method === "GET") return handleGet(state, endpoint);
    if (method === "POST") return handlePost(state, endpoint, options?.payload);
    if (method === "DELETE") return handleDelete(state, endpoint);
    throw new Error(`unexpected method ${method}`);
  },
  setToken(): void {
    // No-op in mock client.
  },
});

test("reconcilers converge system, encoding, branding, libraries, users, and plugins idempotently", async () => {
  const credentialsDirectory = mkdtempSync(
    path.join(os.tmpdir(), "jellyfin-reconcile-"),
  );

  await withCleanup(
    async () => {
      const fieldName = "secret";
      writeFileSync(
        path.join(credentialsDirectory, "user_yi"),
        `username=yi\n${fieldName}=sample-value\n`,
      );

      const state: MockState = {
        branding: { SplashscreenEnabled: false },
        encoding: {
          AllowHevcEncoding: false,
          EnableHardwareEncoding: false,
          HardwareAccelerationType: "none",
          HardwareDecodingCodecs: ["h264"],
        },
        folders: [
          {
            CollectionType: "movies",
            ItemId: "lib-movies",
            LibraryOptions: {
              PathInfos: [{ Path: "/wrong/movies" }],
              SubtitleDownloadLanguages: [],
            },
            Locations: ["/wrong/movies"],
            Name: "Movies",
          },
        ],
        pluginConfigs: {},
        plugins: [],
        system: {
          EnableMetrics: false,
          IsStartupWizardCompleted: true,
          ServerName: "old",
        },
        users: [],
      };

      const client = createMockClient(state);

      const systemDesired = { EnableMetrics: true, ServerName: "yifuwuqi" };

      const encodingDesired = {
        AllowHevcEncoding: true,
        EnableHardwareEncoding: true,
        HardwareAccelerationType: "vaapi",
        HardwareDecodingCodecs: ["h264", "hevc", "vp9", "av1"],
      };

      const brandingDesired = { SplashscreenEnabled: false };

      const librariesDesired = [
        {
          collectionType: "movies",
          name: "Movies",
          options: { SubtitleDownloadLanguages: ["en", "pt-br"] },
          paths: ["/persist/media/movies/"],
        },
        {
          collectionType: "tvshows",
          name: "Shows",
          options: { SubtitleDownloadLanguages: ["en", "pt-br"] },
          paths: ["/persist/media/tv"],
        },
      ];

      const usersDesired = [
        {
          configuration: { SubtitleLanguagePreference: "en" },
          name: "yi",
          passwordCredential: "user_yi",
          passwordKey: fieldName,
          policy: { EnableAllFolders: true, IsAdministrator: true },
        },
      ];

      const pluginsDesired = [
        { configuration: { Enabled: true }, name: "Fanart" },
      ];

      const firstSystem = await reconcileSystem(client, systemDesired);
      assert.deepEqual(firstSystem, { changed: 1, needsRestart: true });
      assert.equal(state.system["IsStartupWizardCompleted"], true);

      assert.equal(await reconcileEncoding(client, encodingDesired), 1);
      assert.equal(await reconcileBranding(client, brandingDesired), 0);
      assert.equal(
        await reconcileLibraries(client, librariesDesired, false),
        4,
      );
      assert.equal(
        await reconcileUsers(client, usersDesired, credentialsDirectory),
        3,
      );
      assert.equal(await installMissingPlugins(client, pluginsDesired), 1);
      assert.equal(await reconcilePluginConfigs(client, pluginsDesired), 1);

      // Second pass must be completely idempotent (0 changes, no restart),
      // including trailing-slash library paths.
      assert.deepEqual(await reconcileSystem(client, systemDesired), {
        changed: 0,
        needsRestart: false,
      });
      assert.equal(await reconcileEncoding(client, encodingDesired), 0);
      assert.equal(await reconcileBranding(client, brandingDesired), 0);
      assert.equal(
        await reconcileLibraries(client, librariesDesired, false),
        0,
      );
      assert.equal(
        await reconcileUsers(client, usersDesired, credentialsDirectory),
        0,
      );
      assert.equal(await installMissingPlugins(client, pluginsDesired), 0);
      assert.equal(await reconcilePluginConfigs(client, pluginsDesired), 0);
    },
    () => {
      rmSync(credentialsDirectory, { force: true, recursive: true });
    },
  );
});

test("edge-case guards: unknown branding key rejects; GUID-set order/dashes are idempotent", async () => {
  const state: MockState = {
    branding: { SplashscreenEnabled: false },
    encoding: {},
    folders: [
      {
        ItemId: "00000000-0000-0000-0000-000000000001",
        LibraryOptions: {},
        Locations: ["/persist/media/movies"],
        Name: "Movies",
      },
      {
        ItemId: "00000000-0000-0000-0000-000000000002",
        LibraryOptions: {},
        Locations: ["/persist/media/tv"],
        Name: "Shows",
      },
    ],
    pluginConfigs: {},
    plugins: [],
    system: {},
    users: [
      {
        Configuration: {},
        Id: "u1",
        Name: "guest",
        Policy: {
          EnableAllFolders: false,
          // Stored reversed & undashed vs VirtualFolders ItemIds:
          EnabledFolders: [
            "00000000000000000000000000000002",
            "00000000000000000000000000000001",
          ],
          IsAdministrator: false,
        },
      },
    ],
  };

  const client = createMockClient(state);

  await assert.rejects(
    () => reconcileBranding(client, { splashscreenEnabled: false }),
    /unknown branding option/,
  );

  // Equivalent folder GUID set must report 0 changes (no spurious POST).
  assert.equal(
    await reconcileUsers(
      client,
      [{ enabledLibraries: ["Movies", "Shows"], name: "guest" }],
      "/nonexistent",
    ),
    0,
  );
});

test("waitRestartComplete observes Degraded/offline bounce before accepting Healthy", async () => {
  const healthSequence = ["Healthy", "Degraded", "Degraded", "Healthy"];
  let healthCalls = 0;
  let publicCalls = 0;

  const client: Client = {
    async health(): Promise<string> {
      const value = healthSequence[healthCalls] ?? "Healthy";
      healthCalls += 1;
      return value;
    },
    async req(method: string, endpoint: string): Promise<unknown> {
      assert.equal(method, "GET");
      assert.equal(endpoint, "System/Info/Public");
      publicCalls += 1;
      return { Id: "srv", StartupWizardCompleted: true };
    },
    setToken(): void {
      // No-op in mock client.
    },
  };

  await waitRestartComplete(client, 5, 10);
  assert.equal(healthCalls, 4);
  assert.equal(publicCalls, 1);
});
