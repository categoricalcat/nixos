import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFileSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";

import { overlaySettings } from "./settings-overlay.ts";
import { withWorkdir } from "./test-support.ts";

const script = path.join(import.meta.dirname, "settings-overlay.ts");

const overlay = {
  extension_settings: {
    connectionManager: {
      profiles: [
        {
          api: "custom",
          "api-url": "http://127.0.0.1:11436/v1",
          contextLength: 32_768,
          id: "nix:yifuwuqi:starry",
          model: "starry",
          name: "yifuwuqi / starry",
          oaiSettings: {
            preset_settings_openai: "Nix - starry",
            temp_openai: 0.9,
          },
          preset: "Nix - starry",
          reasoningSettings: { name: "Blank" },
        },
        {
          api: "custom",
          "api-url": "http://127.0.0.1:11436/v1",
          contextLength: 32_768,
          id: "nix:yifuwuqi:starry:pt-BR",
          model: "starry",
          name: "yifuwuqi / starry (pt-BR)",
          oaiSettings: {
            preset_settings_openai: "Nix - starry (pt-BR)",
            temp_openai: 0.9,
          },
          preset: "Nix - starry (pt-BR)",
          reasoningSettings: { name: "Blank" },
        },
      ],
      selectedProfile: "nix:yifuwuqi:starry",
    },
    sd: { model: "noobai" },
  },
  main_api: "openai",
  oai_settings: {
    chat_completion_source: "custom",
    custom_model: "starry",
    custom_url: "http://127.0.0.1:11436/v1",
    openai_max_context: 32_768,
    preset_settings_openai: "Nix - starry",
  },
  seedPowerUser: { reasoning: { auto_parse: true, separator: "\n" } },
};

const defaults = {
  extension_settings: { connectionManager: { profiles: [] } },
  main_api: "textgenerationwebui",
  oai_settings: { prompts: [{ identifier: "main" }], temp_openai: 1 },
  power_user: { reasoning: { auto_parse: false }, theme: "Dark Lite" },
};

test("usage exits 2", () => {
  const result = spawnSync(process.execPath, [script], { encoding: "utf8" });
  assert.equal(result.status, 2);
});

test("seeds defaults, strips Nix metadata, and stays idempotent", () => {
  const seeded = overlaySettings(defaults, overlay, true);

  const manager = seeded["extension_settings"] as {
    connectionManager: {
      profiles: Record<string, unknown>[];
      selectedProfile: string;
    };
    sd: { model: string };
  };

  assert.equal(seeded["main_api"], "openai");
  assert.equal(seeded["seedPowerUser"], undefined);
  assert.equal(manager.sd.model, "noobai");
  assert.equal(
    manager.connectionManager.selectedProfile,
    "nix:yifuwuqi:starry",
  );
  assert.equal(
    manager.connectionManager.profiles[0]?.["contextLength"],
    undefined,
  );
  assert.equal(
    (seeded["oai_settings"] as { custom_model: string }).custom_model,
    "starry",
  );
  assert.deepEqual(overlaySettings(seeded, overlay, false), seeded);
});

test("preserves user profiles and non-Nix settings", () => {
  const current = overlaySettings(defaults, overlay, true);
  current["customUserPref"] = "keep-me";
  current["main_api"] = "textgenerationwebui";
  (current["oai_settings"] as Record<string, unknown>)["custom_model"] = "user";

  const manager = (
    current["extension_settings"] as {
      connectionManager: {
        profiles: Record<string, unknown>[];
        selectedProfile: string;
      };
    }
  ).connectionManager;

  manager.selectedProfile = "user-uuid-1";
  manager.profiles.push(
    { id: "user-uuid-1", name: "User" },
    { id: "nix:stale", name: "stale" },
  );

  const next = overlaySettings(current, overlay, false);

  const nextManager = (
    next["extension_settings"] as {
      connectionManager: {
        profiles: { id: string }[];
        selectedProfile: string;
      };
    }
  ).connectionManager;

  assert.equal(next["customUserPref"], "keep-me");
  assert.equal(next["main_api"], "textgenerationwebui");
  assert.equal(
    (next["oai_settings"] as { custom_model: string }).custom_model,
    "user",
  );
  assert.equal(nextManager.selectedProfile, "user-uuid-1");
  assert.deepEqual(
    nextManager.profiles.map((profile) => profile.id),
    ["nix:yifuwuqi:starry", "nix:yifuwuqi:starry:pt-BR", "user-uuid-1"],
  );
});

test("injects pt-BR prompts when a pt-BR Nix profile is selected without community settings", () => {
  const current = overlaySettings(defaults, overlay, true);
  (
    current["extension_settings"] as {
      connectionManager: { selectedProfile: string };
    }
  ).connectionManager.selectedProfile = "nix:yifuwuqi:starry:pt-BR";
  const next = overlaySettings(current, overlay, false);

  const prompts = (
    next["oai_settings"] as { prompts: { identifier: string }[] }
  ).prompts;

  assert.equal(prompts.at(-1)?.identifier, "nix-pt-br-language");
});

test("refuses invalid JSON and leaves the target unchanged", () => {
  withWorkdir("st-overlay-", (work) => {
    const target = path.join(work, "settings.json");
    const defaultFile = path.join(work, "default.json");
    const overlayFile = path.join(work, "overlay.json");
    writeFileSync(defaultFile, JSON.stringify(defaults));
    writeFileSync(overlayFile, JSON.stringify(overlay));
    writeFileSync(target, "{broken json");

    const result = spawnSync(
      process.execPath,
      [script, target, defaultFile, overlayFile],
      { encoding: "utf8" },
    );

    assert.notEqual(result.status, 0);
    assert.equal(readFileSync(target, "utf8"), "{broken json");
  });
});

test("creates a 0600 settings file under a 0700 directory", () => {
  withWorkdir("st-overlay-seed-", (work) => {
    const target = path.join(work, "user", "settings.json");
    const defaultFile = path.join(work, "default.json");
    const overlayFile = path.join(work, "overlay.json");
    writeFileSync(defaultFile, JSON.stringify(defaults));
    writeFileSync(overlayFile, JSON.stringify(overlay));

    const result = spawnSync(
      process.execPath,
      [script, target, defaultFile, overlayFile],
      { encoding: "utf8" },
    );

    assert.equal(result.status, 0);
    assert.equal(statSync(path.dirname(target)).mode & 0o777, 0o700);
    assert.equal(statSync(target).mode & 0o777, 0o600);
  });
});
