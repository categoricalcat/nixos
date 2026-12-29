// Loopback HTTP fixtures mirror the host's local-ingress topology.

import assert from "node:assert/strict";
import { test } from "node:test";

import type { AuthStatus, DigarrTransport, JellyfinLookup } from "./client.ts";

import { isRecord } from "../ts-lib/guards.ts";
import { MASKED_SECRET, parseTargets, type TargetRow } from "./merge.ts";
import { reconcile } from "./reconcile.ts";

const maskConfig = (
  config: Record<string, unknown>,
): Record<string, unknown> => {
  const out = structuredClone(config);

  if (typeof out["apiKey"] === "string" && out["apiKey"] !== "") {
    out["apiKey"] = MASKED_SECRET;
  }

  return out;
};

class FakeDigarr implements DigarrTransport {
  isSetupComplete: boolean;
  nextId = 1;
  settings: Record<string, unknown>;
  targets: TargetRow[] = [];
  writes: { method: string; payload: unknown; route: string }[] = [];

  constructor(
    options: {
      initialSettings?: Record<string, unknown>;
      isSetupComplete?: boolean;
    } = {},
  ) {
    this.isSetupComplete = options.isSetupComplete ?? false;
    this.settings = {
      preferences: { scoreThreshold: 0.6 },
      ...options.initialSettings,
    };
  }

  async authenticate(): Promise<AuthStatus> {
    return { authenticated: true, isAdmin: true, userId: 1 };
  }

  async getHealth(): Promise<Record<string, unknown>> {
    return { dbBackend: "postgres", status: "ok" };
  }

  async req(
    method: string,
    route: string,
    payload?: unknown,
  ): Promise<unknown> {
    if (method === "GET") return this.handleGet(route);
    this.writes.push({ method, payload: structuredClone(payload), route });

    if (method === "POST" && route === "/api/v1/setup/complete") {
      this.isSetupComplete = true;
      if (isRecord(payload)) Object.assign(this.settings, payload);
      return undefined;
    }

    if (
      method === "PATCH" &&
      route === "/api/v1/settings" &&
      isRecord(payload)
    ) {
      return this.patchSettings(payload);
    }

    if (method === "POST" && route === "/api/v1/targets" && isRecord(payload)) {
      const id = this.nextId;
      this.nextId += 1;
      this.targets.push({
        config: isRecord(payload["config"])
          ? structuredClone(payload["config"])
          : {},
        enabled: true,
        id,
        name: String(payload["name"] ?? ""),
        owned: true,
        type: String(payload["type"] ?? ""),
        userId: 1,
      });
      return { id };
    }

    if (
      method === "PATCH" &&
      route.startsWith("/api/v1/targets/") &&
      isRecord(payload)
    ) {
      this.patchTarget(Number(route.slice("/api/v1/targets/".length)), payload);
      return undefined;
    }

    throw new Error(`unexpected ${method} ${route}`);
  }

  private handleGet(route: string): unknown {
    if (route === "/api/v1/setup/status") {
      return { setupComplete: this.isSetupComplete };
    }

    if (route === "/api/v1/settings") return this.maskedSettings();

    if (route === "/api/v1/targets") {
      return this.targets.map((row) => ({
        ...structuredClone(row),
        config: maskConfig(row.config),
      }));
    }

    throw new Error(`unexpected GET ${route}`);
  }

  private maskedSettings(): Record<string, unknown> {
    const out = structuredClone(this.settings);

    for (const key of ["lidarrApiKey", "jellyfinApiKey"]) {
      if (typeof out[key] === "string" && out[key] !== "") {
        out[key] = MASKED_SECRET;
      }
    }

    return out;
  }

  private patchSettings(payload: Record<string, unknown>): unknown {
    const { preferences, ...rest } = payload;
    Object.assign(this.settings, rest);

    if (isRecord(preferences)) {
      this.settings["preferences"] = {
        ...(isRecord(this.settings["preferences"]) &&
          this.settings["preferences"]),
        ...preferences,
      };
    }

    return this.maskedSettings();
  }

  private patchTarget(id: number, payload: Record<string, unknown>): void {
    const row = this.targets.find((entry) => entry.id === id);
    assert.ok(row !== undefined, `missing target ${id}`);
    if (typeof payload["name"] === "string") row.name = payload["name"];

    if (typeof payload["enabled"] === "boolean") {
      row.enabled = payload["enabled"];
    }

    if (isRecord(payload["config"])) {
      row.config = { ...row.config, ...payload["config"] };
    }
  }
}

const targets = parseTargets({
  ai: {
    baseUrl: "http://127.0.0.1:11436/v1",
    model: "qwen3.5-9b",
    provider: "openai-compatible",
  },
  allowedOrigin: "https://digarr.aset.love",
  baseUrl: "http://127.0.0.1:24086",
  jellyfin: {
    apiKeyCredential: "jellyfin_api_key",
    libraryName: "Music",
    url: "http://127.0.0.1:24096",
    username: "yi",
  },
  lidarr: {
    apiKeyCredential: "lidarr_api_key",
    publicUrl: "https://lidarr.aset.love",
    url: "http://127.0.0.1:24686",
  },
  proxyUser: "yi",
  slskd: {
    apiKeyCredential: "slskd_api_key",
    lidarrDownloadPath: "/persist/media/downloads/soulseek",
    url: "http://127.0.0.1:24530",
  },
});

const jellyfinStub: JellyfinLookup = {
  async resolve() {
    return { libraryId: "music-lib-guid", userId: "yi-guid" };
  },
};

test("reconcile completes setup, wires every integration, links slskd to lidarr, and is idempotent", async () => {
  const digarr = new FakeDigarr({ isSetupComplete: false });

  const credentials = {
    jellyfinApiKey: "jf-secret-1",
    lidarrApiKey: "lidarr-secret-1",
    slskdApiKey: "slskd-secret-1",
  };

  const first = await reconcile(targets, {
    credentials,
    digarr,
    jellyfin: jellyfinStub,
    waitDeadlineSec: 5,
  });

  // setup + settings + 3 targets (lidarr, slskd, jellyfin-playlist)
  assert.equal(first.changes, 5);
  assert.equal(digarr.isSetupComplete, true);
  assert.equal(digarr.settings["lidarrUrl"], "http://127.0.0.1:24686");
  assert.equal(digarr.settings["lidarrApiKey"], "lidarr-secret-1");
  assert.equal(digarr.settings["aiModel"], "qwen3.5-9b");
  assert.equal(digarr.settings["jellyfinUserId"], "yi-guid");
  assert.equal(digarr.settings["jellyfinLibraryId"], "music-lib-guid");
  assert.deepEqual(digarr.settings["preferences"], {
    lidarrPublicUrl: "https://lidarr.aset.love",
    scoreThreshold: 0.6,
  });

  const lidarrTarget = digarr.targets.find((row) => row.type === "lidarr");
  const slskdTarget = digarr.targets.find((row) => row.type === "slskd");

  const jfTarget = digarr.targets.find(
    (row) => row.type === "jellyfin-playlist",
  );

  assert.ok(lidarrTarget !== undefined);
  assert.ok(slskdTarget !== undefined);
  assert.ok(jfTarget !== undefined);
  assert.deepEqual(lidarrTarget.config, { useServerConnection: true });
  assert.equal(slskdTarget.config["lidarrTargetId"], lidarrTarget.id);
  assert.equal(
    slskdTarget.config["lidarrDownloadPath"],
    "/persist/media/downloads/soulseek",
  );
  assert.equal(jfTarget.config["userId"], "yi-guid");

  // Second run reports zero drift while propagating rotated SOPS secrets.
  digarr.writes.length = 0;

  const second = await reconcile(targets, {
    credentials: {
      jellyfinApiKey: "jf-secret-2",
      lidarrApiKey: "lidarr-secret-2",
      slskdApiKey: "slskd-secret-2",
    },
    digarr,
    jellyfin: jellyfinStub,
    waitDeadlineSec: 5,
  });

  assert.equal(second.changes, 0);
  assert.equal(digarr.settings["lidarrApiKey"], "lidarr-secret-2");
  assert.equal(digarr.settings["jellyfinApiKey"], "jf-secret-2");
  assert.equal(slskdTarget.config["apiKey"], "slskd-secret-2");
  assert.equal(jfTarget.config["apiKey"], "jf-secret-2");
  assert.ok(digarr.writes.every((write) => write.method === "PATCH"));
});

test("reconcile preserves UI-managed targets of the same type and recovers from setting drift", async () => {
  const digarr = new FakeDigarr({
    initialSettings: { lidarrUrl: "http://127.0.0.1:9999" },
    isSetupComplete: true,
  });

  const uiSlskd: TargetRow = {
    config: { apiKey: "user-key", url: "http://127.0.0.1:5030" },
    enabled: true,
    id: 77,
    name: "My Custom Soulseek",
    owned: true,
    type: "slskd",
    userId: 1,
  };

  digarr.targets.push(structuredClone(uiSlskd));

  const credentials = {
    jellyfinApiKey: "jf-secret-1",
    lidarrApiKey: "lidarr-secret-1",
    slskdApiKey: "slskd-secret-1",
  };

  const first = await reconcile(targets, {
    credentials,
    digarr,
    jellyfin: jellyfinStub,
    waitDeadlineSec: 5,
  });

  assert.equal(first.changes, 4);
  assert.equal(digarr.settings["lidarrUrl"], "http://127.0.0.1:24686");
  assert.deepEqual(
    digarr.targets.find((row) => row.id === 77),
    uiSlskd,
  );
  assert.ok(
    digarr.targets.some(
      (row) => row.type === "slskd" && row.name === "Soulseek (slskd)",
    ),
  );

  // Drift a setting and confirm reconcile restores it while keeping the UI target intact.
  digarr.settings["aiModel"] = "wrong-model";

  const recovered = await reconcile(targets, {
    credentials,
    digarr,
    jellyfin: jellyfinStub,
    waitDeadlineSec: 5,
  });

  assert.equal(recovered.changes, 1);
  assert.equal(digarr.settings["aiModel"], "qwen3.5-9b");
  assert.deepEqual(
    digarr.targets.find((row) => row.id === 77),
    uiSlskd,
  );
});
