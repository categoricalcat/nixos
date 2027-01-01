// Strict schema parsing and validation for Nix-generated arr-reconcile targets:
// validates apps, qBittorrent settings, Lidarr/Readarr profile targets, and
// Prowlarr indexer declarations while failing closed on duplicates, unknown
// Readarr profile keys, generic removed implementations, or overlap between
// declared and removed indexers.

import { isRecord } from "../ts-lib/guards.ts";
import {
  decodeOrThrow,
  NonBlankString,
  NonEmptyString,
  Port,
  RecordUnknown,
  Schema,
} from "../ts-lib/schema.ts";
import { indexerIdentityKey } from "./prowlarr.ts";

const optionalRecord = Schema.optionalKey(RecordUnknown);
const optionalString = Schema.optionalKey(NonEmptyString);
const optionalBool = Schema.optionalKey(Schema.Boolean);

const optionalNumber = Schema.optionalKey(
  Schema.Finite.check(Schema.isGreaterThanOrEqualTo(0)),
);

const names = Schema.mutable(Schema.Array(NonBlankString));
const requiredNames = names.check(Schema.isMinLength(1));

const Readarr = Schema.Struct({
  allowedLanguages: Schema.optionalKey(Schema.String),
  ignored: Schema.optionalKey(names),
  minPages: optionalNumber,
  minPopularity: optionalNumber,
  name: NonEmptyString,
  skipMissingDate: optionalBool,
  skipMissingIsbn: optionalBool,
  skipPartsAndSets: optionalBool,
  skipSeriesSecondary: optionalBool,
});

const Lidarr = Schema.Struct({
  name: NonEmptyString,
  primaryAlbumTypes: requiredNames,
  releaseStatuses: requiredNames,
  secondaryAlbumTypes: requiredNames,
});

const Quality = Schema.Struct({
  allowed: requiredNames,
  cutoff: NonEmptyString,
  name: NonEmptyString,
  upgradeAllowed: Schema.Boolean,
});

const App = Schema.Struct({
  apiVersion: NonEmptyString,
  category: optionalString,
  categoryField: optionalString,
  mediaManagement: optionalRecord,
  metadataProfiles: Schema.optionalKey(Schema.Array(RecordUnknown)),
  naming: optionalRecord,
  qualityProfiles: Schema.optionalKey(Schema.Array(Quality)),
  rootFolder: NonEmptyString,
  url: NonEmptyString,
});

const Indexer = Schema.Struct({
  definitionName: optionalString,
  fields: optionalRecord,
  flaresolverr: Schema.Boolean,
  implementation: NonEmptyString,
  name: NonEmptyString,
  required: Schema.Boolean,
  schemaName: optionalString,
});

const Config = Schema.Struct({
  apps: RecordUnknown,
  flaresolverrUrl: NonEmptyString,
  prowlarrDomain: NonEmptyString,
  prowlarrIndexers: Schema.Array(Indexer),
  prowlarrUrl: NonEmptyString,
  qbittorrent: Schema.Struct({
    host: NonEmptyString,
    port: Port,
    urlBase: Schema.String,
    useSsl: Schema.Boolean,
  }),
  removedProwlarrApps: Schema.optionalKey(names),
  removedProwlarrIndexers: Schema.optionalKey(names),
});

export type ProwlarrIndexerTarget = typeof Indexer.Type;
const GENERIC_IMPLEMENTATIONS = new Set(["cardigann", "torznab"]);

// A partial Lidarr declaration must fail instead of falling through to Readarr.
const metadataProfile = (entry: Record<string, unknown>, context: string) => {
  if (
    ["primaryAlbumTypes", "secondaryAlbumTypes", "releaseStatuses"].some(
      (key) => entry[key] !== undefined,
    )
  ) {
    return decodeOrThrow(Lidarr, entry, context);
  }

  for (const key of Object.keys(entry)) {
    if (!Object.hasOwn(Readarr.fields, key)) {
      throw new Error(`invalid ${context}: unknown Readarr field '${key}'`);
    }
  }

  return decodeOrThrow(Readarr, entry, context);
};

const checkProfiles = (
  profiles: readonly { name: string }[],
  context: string,
) => {
  const seen = new Set<string>();

  for (const { name } of profiles) {
    const lower = name.toLowerCase();

    if (seen.has(lower)) {
      throw new Error(`invalid ${context}: duplicate profile name ${name}`);
    }

    seen.add(lower);
  }
};

const parseAppTarget = (name: string, value: unknown) => {
  const context = `apps.${name}`;

  if (
    isRecord(value) &&
    value["naming"] !== undefined &&
    !isRecord(value["naming"])
  ) {
    throw new Error(`invalid ${context}.naming: expected object`);
  }

  const { metadataProfiles, ...app } = decodeOrThrow(App, value, context);

  if ((app.category === undefined) !== (app.categoryField === undefined)) {
    throw new Error(
      `invalid ${context}: category and categoryField must both be set or both omitted`,
    );
  }

  checkProfiles(app.qualityProfiles ?? [], context);

  const profiles = metadataProfiles?.map((entry, index) =>
    metadataProfile(entry, `${context}.metadataProfiles[${index}]`),
  );

  if (profiles?.some((profile) => profile.name.toLowerCase() === "none")) {
    throw new Error(`invalid ${context}: refusing built-in None profile`);
  }

  checkProfiles(profiles ?? [], context);
  return {
    ...app,
    ...(profiles !== undefined && { metadataProfiles: profiles }),
  };
};

export type AppTargets = ReturnType<typeof parseAppTarget>;

const checkIndexers = ({
  prowlarrIndexers,
  removedProwlarrIndexers = [],
}: typeof Config.Type) => {
  if (prowlarrIndexers.length === 0) {
    throw new Error("invalid reconcile targets: missing prowlarrIndexers");
  }

  const removedSet = new Set<string>();

  for (const id of removedProwlarrIndexers) {
    const lower = id.toLowerCase();

    if (GENERIC_IMPLEMENTATIONS.has(lower)) {
      throw new Error(
        `invalid targets.removedProwlarrIndexers: refusing generic implementation '${id}'`,
      );
    }

    removedSet.add(lower);
  }

  const seenNames = new Set<string>();
  const seenKeys = new Set<string>();

  for (const [index, target] of prowlarrIndexers.entries()) {
    if (
      target.implementation.toLowerCase() === "cardigann" &&
      target.definitionName === undefined
    ) {
      throw new Error(
        `invalid prowlarrIndexers[${index}].definitionName: expected string`,
      );
    }

    const normalizedName = target.name.toLowerCase();
    const identityKey = indexerIdentityKey(target);
    const impl = target.implementation.toLowerCase();
    const definition = target.definitionName?.toLowerCase();

    if (seenNames.has(normalizedName)) {
      throw new Error(
        `invalid reconcile targets: duplicate prowlarrIndexer name ${target.name}`,
      );
    }

    if (seenKeys.has(identityKey)) {
      throw new Error(
        `invalid reconcile targets: duplicate prowlarrIndexer identity ${identityKey}`,
      );
    }

    const conflict = [definition, impl].find(
      (candidate): candidate is string =>
        candidate !== undefined && removedSet.has(candidate),
    );

    if (conflict !== undefined) {
      throw new Error(
        `invalid reconcile targets: prowlarrIndexer ${target.name} (${conflict}) also listed in removedProwlarrIndexers`,
      );
    }

    seenNames.add(normalizedName);
    seenKeys.add(identityKey);
  }
};

export const parseTargets = (value: unknown) => {
  if (!isRecord(value)) {
    throw new Error("invalid reconcile targets: expected object");
  }

  if (!isRecord(value["apps"]) || Object.keys(value["apps"]).length === 0) {
    throw new Error("invalid reconcile targets: missing apps");
  }

  const config = decodeOrThrow(Config, value, "invalid reconcile targets");
  checkIndexers(config);

  const apps = Object.fromEntries(
    Object.entries(config.apps).map(([name, entry]) => [
      name,
      parseAppTarget(name, entry),
    ]),
  );

  const removedApps = config.removedProwlarrApps ?? [];

  for (const removed of removedApps) {
    if (Object.hasOwn(apps, removed.toLowerCase())) {
      throw new Error(
        `invalid reconcile targets: removedProwlarrApps entry '${removed}' is also declared in apps`,
      );
    }
  }

  return { ...config, apps };
};

export type Targets = ReturnType<typeof parseTargets>;
