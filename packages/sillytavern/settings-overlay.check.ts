// Integration check against the evaluated Nix overlay and upstream default
// settings.json. Ported from settings-overlay-test.sh.

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFileSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";

import { usage } from "../ts-lib/cli.ts";
import { withWorkdir } from "../ts-lib/fs.ts";
import { isRecord } from "../ts-lib/guards.ts";
import { stringifyJson } from "../ts-lib/json.ts";
import { readObjectFile } from "./json.ts";
import { PT_BR_LANG_ID, PT_BR_PRESET_SUFFIX } from "./pt-br-preset.ts";
import { stripNixProfile } from "./settings-overlay.ts";

type ConnectionManager = {
  profiles: Record<string, unknown>[];
  selectedProfile: unknown;
};

const connectionManagerOf = (
  settings: Record<string, unknown>,
): ConnectionManager =>
  (
    settings["extension_settings"] as {
      connectionManager: ConnectionManager;
    }
  ).connectionManager;

const isSubset = (actual: unknown, expected: unknown): boolean => {
  if (isRecord(expected)) {
    return (
      isRecord(actual) &&
      Object.entries(expected).every(([key, value]) =>
        isSubset(actual[key], value),
      )
    );
  }

  if (Array.isArray(expected)) {
    return (
      Array.isArray(actual) &&
      expected.every((entry) => actual.some((item) => isSubset(item, entry)))
    );
  }

  return actual === expected;
};

const forcedThemeValue = (
  themePower: unknown,
  key: string,
  fallback: unknown,
): unknown =>
  isRecord(themePower) && Object.hasOwn(themePower, key)
    ? themePower[key]
    : fallback;

const assertProfileOai = (
  nextOai: Record<string, unknown>,
  profile: Record<string, unknown>,
  overlay: Record<string, unknown>,
): void => {
  const oaiSettings = profile["oaiSettings"] as Record<string, unknown>;

  for (const [key, value] of Object.entries(oaiSettings)) {
    assert.deepEqual(nextOai[key], value);
  }

  assert.equal(nextOai["chat_completion_source"], profile["api"]);
  assert.equal(nextOai["custom_url"], profile["api-url"]);
  assert.equal(nextOai["custom_model"], profile["model"]);
  assert.equal(nextOai["openai_max_context"], profile["contextLength"]);
  const common = overlay["oai_settings"] as Record<string, unknown>;
  const preset = typeof profile["preset"] === "string" ? profile["preset"] : "";

  if (Object.hasOwn(common, "prompts")) {
    const expected = preset.endsWith(PT_BR_PRESET_SUFFIX)
      ? (overlay["ptBrOaiSettings"] as Record<string, unknown>)
      : common;

    assert.deepEqual(nextOai["prompts"], expected["prompts"]);
    assert.deepEqual(nextOai["prompt_order"], expected["prompt_order"]);
    assert.equal(
      nextOai["bias_preset_selected"],
      common["bias_preset_selected"],
    );
  } else if (preset.endsWith(PT_BR_PRESET_SUFFIX)) {
    assert.ok(
      (nextOai["prompts"] as { content: string; identifier: string }[]).some(
        (prompt) =>
          prompt.identifier === PT_BR_LANG_ID &&
          prompt.content === "Reply in Brazilian Portuguese (pt-BR).",
      ),
    );
  }

  assert.deepEqual(
    (nextOai["bias_presets"] as Record<string, unknown>)["User bias"],
    [{ id: "user-bias", text: "word", value: 1 }],
  );
};

const main = (): void => {
  const [overlayBin, defaultFile, overlayJson] = process.argv.slice(2);

  if (
    overlayBin === undefined ||
    defaultFile === undefined ||
    overlayJson === undefined
  ) {
    usage(
      "usage: settings-overlay.check.ts <overlay-bin> <default-settings.json> <nix-overlay.json>",
    );
    return;
  }

  const overlay = readObjectFile(overlayJson, "overlay");
  const defaults = readObjectFile(defaultFile, "defaults");

  withWorkdir("st-overlay-check-", (work) => {
    const target = path.join(work, "state", "default-user", "settings.json");

    const runOverlay = () => {
      const result = spawnSync(overlayBin, [target, defaultFile, overlayJson], {
        encoding: "utf8",
      });

      assert.equal(result.status, 0, result.stderr);
    };

    const readTarget = () => readObjectFile(target, target);

    const writeTarget = (value: unknown) => {
      writeFileSync(target, stringifyJson(value));
    };

    const assertIdempotent = () => {
      const snapshot = readFileSync(target, "utf8");
      runOverlay();
      assert.equal(readFileSync(target, "utf8"), snapshot);
    };

    runOverlay();
    assert.equal(statSync(path.dirname(target)).mode & 0o777, 0o700);
    assert.equal(statSync(target).mode & 0o777, 0o600);

    const seeded = readTarget();
    const expectedOai = overlay["oai_settings"];
    assert.equal(seeded["main_api"], "openai");
    assert.equal(Object.hasOwn(seeded, "seedPowerUser"), false);
    assert.equal(Object.hasOwn(seeded, "themePowerUser"), false);
    assert.equal(Object.hasOwn(seeded, "ptBrOaiSettings"), false);
    assert.ok(isSubset(seeded["oai_settings"], expectedOai));
    const seedPower = overlay["seedPowerUser"];
    const themePower = overlay["themePowerUser"];
    const defaultPower = defaults["power_user"];
    assert.ok(
      isRecord(seeded["power_user"]) &&
        isRecord(seedPower) &&
        isRecord(defaultPower),
    );
    assert.ok(isSubset(seeded["power_user"], seedPower));
    assert.equal(
      seeded["power_user"]["theme"],
      forcedThemeValue(themePower, "theme", defaultPower["theme"]),
    );
    assert.equal(
      seeded["power_user"]["main_text_color"],
      forcedThemeValue(
        themePower,
        "main_text_color",
        defaultPower["main_text_color"],
      ),
    );

    const expectedConnectionManager = connectionManagerOf(overlay);
    const seededConnectionManager = connectionManagerOf(seeded);
    assert.equal(
      seededConnectionManager.selectedProfile,
      expectedConnectionManager.selectedProfile,
    );
    assert.deepEqual(
      seededConnectionManager.profiles,
      expectedConnectionManager.profiles.map((profile) =>
        stripNixProfile(profile),
      ),
    );

    if ((overlay["extension_settings"] as { sd?: unknown }).sd !== undefined) {
      const seededSd = (
        seeded["extension_settings"] as {
          sd: { prompts: Record<string, unknown> };
        }
      ).sd;

      assert.equal(typeof seededSd.prompts["0"], "string");
    }

    assert.deepEqual(
      seededConnectionManager.profiles
        .filter(
          (profile) =>
            profile["id"] === "nix:yitaishi:cyrogen-vesper-31b-uncensored",
        )
        .map((profile) => profile["model"]),
      ["cyrogen-vesper-31b-uncensored"],
    );
    assertIdempotent();

    const mutated = readTarget();
    mutated["customUserPref"] = "keep-me";
    const power = mutated["power_user"] as Record<string, unknown>;
    power["default_persona"] = "persona.png";
    power["theme"] = "Dark Lite";
    power["main_text_color"] = "rgba(1, 2, 3, 1)";
    const reasoning = power["reasoning"] as Record<string, unknown>;
    reasoning["auto_parse"] = false;
    delete reasoning["separator"];
    mutated["main_api"] = "textgenerationwebui";
    const oai = mutated["oai_settings"] as Record<string, unknown>;
    oai["chat_completion_source"] = "openrouter";
    oai["custom_url"] = "https://example.invalid/v1";
    oai["custom_model"] = "user-custom-model";
    oai["openai_max_context"] = 131_072;
    oai["temp_openai"] = 0.7;
    oai["reasoning_effort"] = "high";
    oai["custom_prompt_post_processing"] = "";
    oai["prompts"] = [{ identifier: "user-prompt" }];
    oai["prompt_order"] = [{ character_id: 1, order: [] }];
    oai["bias_preset_selected"] = "User bias";
    const biasPresets = (oai["bias_presets"] ?? {}) as Record<string, unknown>;
    biasPresets["User bias"] = [{ id: "user-bias", text: "word", value: 1 }];
    oai["bias_presets"] = biasPresets;
    const manager = connectionManagerOf(mutated);
    manager.selectedProfile = "user-uuid-1";
    manager.profiles.push(
      { id: "nix:yifuwuqi:gemma-4-12b", mode: "cc", name: "stale-censored" },
      {
        api: "openrouter",
        id: "user-uuid-1",
        mode: "cc",
        name: "User OpenRouter",
      },
    );
    writeTarget(mutated);
    const userOai = readTarget()["oai_settings"];
    runOverlay();
    assert.deepEqual(readTarget()["oai_settings"], userOai);

    const preserved = readTarget();
    assert.equal(preserved["customUserPref"], "keep-me");
    const preservedPower = preserved["power_user"] as Record<string, unknown>;
    assert.equal(preservedPower["default_persona"], "persona.png");
    assert.equal(preservedPower["theme"], "Dark Lite");
    assert.equal(preservedPower["main_text_color"], "rgba(1, 2, 3, 1)");
    assert.equal(
      (preservedPower["reasoning"] as Record<string, unknown>)["auto_parse"],
      false,
    );
    assert.equal(
      (preservedPower["reasoning"] as Record<string, unknown>)["separator"],
      (overlay["seedPowerUser"] as { reasoning: { separator: unknown } })
        .reasoning.separator,
    );
    assert.equal(preserved["main_api"], "textgenerationwebui");
    const preservedManager = connectionManagerOf(preserved);
    assert.equal(preservedManager.selectedProfile, "user-uuid-1");
    assert.deepEqual(
      preservedManager.profiles.map((profile) => String(profile["id"])),
      [
        ...expectedConnectionManager.profiles.map((profile) =>
          String(profile["id"]),
        ),
        "user-uuid-1",
      ],
    );
    assertIdempotent();

    for (const selection of ["", null]) {
      const current = readTarget();
      connectionManagerOf(current).selectedProfile = selection;
      writeTarget(current);
      runOverlay();
      assert.deepEqual(readTarget()["oai_settings"], userOai);
      assertIdempotent();
    }

    for (const profile of expectedConnectionManager.profiles) {
      const current = readTarget();
      connectionManagerOf(current).selectedProfile = profile["id"];
      writeTarget(current);
      runOverlay();
      const next = readTarget();
      assert.equal(connectionManagerOf(next).selectedProfile, profile["id"]);
      assert.equal(next["main_api"], "openai");
      assert.equal(Object.hasOwn(next, "ptBrOaiSettings"), false);
      assertProfileOai(
        next["oai_settings"] as Record<string, unknown>,
        profile,
        overlay,
      );
      assertIdempotent();
    }

    const removed = readTarget();
    connectionManagerOf(removed).selectedProfile = "nix:yifuwuqi:gemma-4-12b";
    writeTarget(removed);
    runOverlay();
    const restored = readTarget();
    assert.equal(restored["main_api"], "openai");
    assert.equal(
      connectionManagerOf(restored).selectedProfile,
      expectedConnectionManager.selectedProfile,
    );
    assertIdempotent();

    for (const bad of ["{broken json", "", "[1, 2, 3]", "{}\n{}", "null\n{}"]) {
      writeFileSync(target, bad);

      const result = spawnSync(overlayBin, [target, defaultFile, overlayJson], {
        encoding: "utf8",
      });

      assert.notEqual(result.status, 0);
      assert.equal(readFileSync(target, "utf8"), bad);
    }
  });
};

main();
