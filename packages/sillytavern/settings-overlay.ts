// Idempotently overlay Nix-owned SillyTavern settings onto a mutable
// settings.json without clobbering unrelated user settings or user profiles.
//
// Invariants (checked by settings-overlay.test.ts and settings-overlay.check.ts):
// - Object overlay uses mergeUnknown (recursive on plain objects; arrays replaced).
// - power_user: isInitial merges seedPowerUser via mergeUnknown; subsequent runs
//   only fillMissing (null/undefined slots). themePowerUser always applies.
// - Connection profiles: Nix (`nix:*`) profiles replace prior `nix:*` entries
//   with transient metadata stripped; user profiles are preserved.
// - An active Nix profile drives main_api, oai_settings (including pt-BR
//   prompt overlay/injection for `(pt-BR)` presets), and reasoning settings;
//   a non-Nix or empty selection leaves main_api and oai_settings untouched.

import { existsSync } from "node:fs";

import { runCli, usage } from "../ts-lib/cli.ts";
import { isRecord } from "../ts-lib/guards.ts";
import { fillMissing, mergeUnknown, stringifyJson } from "../ts-lib/json.ts";
import { decodeJsonFile, Schema } from "../ts-lib/schema.ts";
import { readObjectFile, writePrivateFile } from "./json.ts";
import { injectPtBr, PT_BR_PRESET_SUFFIX } from "./pt-br-preset.ts";

const asRecord = (value: unknown): Record<string, unknown> =>
  isRecord(value) ? value : {};

const asArray = (value: unknown): unknown[] =>
  Array.isArray(value) ? value : [];

const profileId = (profile: unknown): string =>
  isRecord(profile) ? String(profile["id"] ?? "") : "";

export const stripNixProfile = (profile: unknown): unknown => {
  if (!isRecord(profile)) return profile;
  const next = { ...profile };
  delete next["contextLength"];
  delete next["oaiSettings"];
  delete next["reasoningSettings"];
  return next;
};

const findProfile = (
  profiles: unknown[],
  selected: unknown,
): null | Record<string, unknown> => {
  const match = profiles.find(
    (profile) => isRecord(profile) && profile["id"] === selected,
  );

  return isRecord(match) ? match : null;
};

const resolveSelectedProfile = (
  isInitial: boolean,
  connectionManager: Record<string, unknown>,
  defaultSelected: unknown,
  nextProfiles: unknown[],
): unknown => {
  if (isInitial) return defaultSelected;

  const currentSelected = connectionManager["selectedProfile"];

  if (
    Object.hasOwn(connectionManager, "selectedProfile") &&
    (currentSelected == null || currentSelected === "")
  ) {
    return currentSelected;
  }

  if (
    typeof currentSelected === "string" &&
    nextProfiles.some(
      (profile) => isRecord(profile) && profile["id"] === currentSelected,
    )
  ) {
    return currentSelected;
  }

  return defaultSelected;
};

const resolveActiveNixOai = (
  baseOai: Record<string, unknown>,
  activeNix: Record<string, unknown>,
  ptBrOaiSettings: unknown,
): Record<string, unknown> => {
  const oai = {
    ...baseOai,
    ...asRecord(activeNix["oaiSettings"]),
    chat_completion_source:
      activeNix["api"] ?? baseOai["chat_completion_source"],
    custom_model: activeNix["model"] ?? baseOai["custom_model"],
    custom_url: activeNix["api-url"] ?? baseOai["custom_url"],
    openai_max_context:
      activeNix["contextLength"] ?? baseOai["openai_max_context"],
  };

  const preset =
    typeof activeNix["preset"] === "string" ? activeNix["preset"] : "";

  return preset.endsWith(PT_BR_PRESET_SUFFIX) && isRecord(ptBrOaiSettings)
    ? { ...oai, ...ptBrOaiSettings }
    : oai;
};

const resolvePowerUser = (
  currentPowerUser: Record<string, unknown>,
  seedPowerUser: Record<string, unknown>,
  themePowerUser: Record<string, unknown>,
  activeNix: null | Record<string, unknown>,
  isInitial: boolean,
): Record<string, unknown> => {
  const nextPowerUser = isInitial
    ? asRecord(mergeUnknown(currentPowerUser, seedPowerUser))
    : { ...currentPowerUser };

  if (!isInitial) {
    fillMissing(nextPowerUser, seedPowerUser);
  }

  if (activeNix !== null) {
    nextPowerUser["reasoning"] = mergeUnknown(
      asRecord(nextPowerUser["reasoning"]),
      asRecord(activeNix["reasoningSettings"]),
    );
  }

  return { ...nextPowerUser, ...themePowerUser };
};

const maybeInjectPtBr = (
  merged: Record<string, unknown>,
  ptBrOaiSettings: unknown,
): void => {
  if (isRecord(ptBrOaiSettings) || !isRecord(merged["extension_settings"])) {
    return;
  }

  const manager = asRecord(merged["extension_settings"]["connectionManager"]);

  const selected = findProfile(
    asArray(manager["profiles"]),
    manager["selectedProfile"],
  );

  const preset =
    selected !== null && typeof selected["preset"] === "string"
      ? selected["preset"]
      : "";

  if (preset.endsWith(PT_BR_PRESET_SUFFIX)) {
    merged["oai_settings"] = injectPtBr(asRecord(merged["oai_settings"]));
  }
};

export const overlaySettings = (
  base: Record<string, unknown>,
  overlay: Record<string, unknown>,
  isInitial: boolean,
): Record<string, unknown> => {
  const settings = structuredClone(base);

  const connectionOverlay = asRecord(
    asRecord(overlay["extension_settings"])["connectionManager"],
  );

  const rawNixProfiles = asArray(connectionOverlay["profiles"]);
  const nixProfiles = rawNixProfiles.map((profile) => stripNixProfile(profile));
  const defaultSelected = connectionOverlay["selectedProfile"] ?? null;

  const connectionManager = asRecord(
    asRecord(settings["extension_settings"])["connectionManager"],
  );

  const userProfiles = asArray(connectionManager["profiles"]).filter(
    (profile) => !profileId(profile).startsWith("nix:"),
  );

  const nextProfiles = [...nixProfiles, ...userProfiles];

  const nextSelected = resolveSelectedProfile(
    isInitial,
    connectionManager,
    defaultSelected,
    nextProfiles,
  );

  const activeNix = findProfile(rawNixProfiles, nextSelected);
  const scalarOverlay = structuredClone(overlay);

  if (isRecord(scalarOverlay["extension_settings"])) {
    delete scalarOverlay["extension_settings"]["connectionManager"];
  }

  delete scalarOverlay["seedPowerUser"];
  delete scalarOverlay["themePowerUser"];
  delete scalarOverlay["ptBrOaiSettings"];

  if (activeNix === null) {
    delete scalarOverlay["main_api"];
    delete scalarOverlay["oai_settings"];
  } else {
    scalarOverlay["oai_settings"] = resolveActiveNixOai(
      asRecord(scalarOverlay["oai_settings"]),
      activeNix,
      overlay["ptBrOaiSettings"],
    );
  }

  settings["power_user"] = resolvePowerUser(
    asRecord(settings["power_user"]),
    asRecord(overlay["seedPowerUser"]),
    asRecord(overlay["themePowerUser"]),
    activeNix,
    isInitial,
  );

  const merged = asRecord(mergeUnknown(settings, scalarOverlay));
  const nextExtension = asRecord(merged["extension_settings"]);
  merged["extension_settings"] = {
    ...nextExtension,
    connectionManager: {
      ...asRecord(nextExtension["connectionManager"]),
      profiles: nextProfiles,
      selectedProfile: nextSelected,
    },
  };
  maybeInjectPtBr(merged, overlay["ptBrOaiSettings"]);

  return merged;
};

const parseSettingsObject = (file: string): Record<string, unknown> => {
  const parsed = decodeJsonFile(Schema.Unknown, file);

  if (!isRecord(parsed)) {
    throw new Error(`refusing to overwrite invalid JSON object in ${file}`);
  }

  return parsed;
};

const run = (
  target: string,
  defaultFile: string,
  overlayFile: string,
): void => {
  const overlay = readObjectFile(overlayFile, "overlay");
  const exists = existsSync(target);

  const base = exists
    ? parseSettingsObject(target)
    : readObjectFile(defaultFile, defaultFile);

  const next = overlaySettings(base, overlay, !exists);
  writePrivateFile(target, stringifyJson(next));
};

if (import.meta.main) {
  const [target, defaultFile, overlayFile] = process.argv.slice(2);

  if (
    target !== undefined &&
    defaultFile !== undefined &&
    overlayFile !== undefined &&
    process.argv.length === 5
  ) {
    await runCli("sillytavern-settings-overlay", () => {
      run(target, defaultFile, overlayFile);
    });
  } else {
    usage(
      `usage: ${process.argv[1] ?? "sillytavern-settings-overlay"} <target-settings.json> <default-settings.json> <overlay.json>`,
    );
  }
}
