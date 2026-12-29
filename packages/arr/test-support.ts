// Servarr fixtures speak the LAN HTTP listeners; https would not be those URLs.
/* eslint-disable sonarjs/no-clear-text-protocols */

// Shared node:test support for the arr suite: typed targets fixtures, the
// FakeClient Servarr transport, and stdout capture.
//
// Evidence label: the package is type-checked (tsc --noEmit at build),
// example-tested and seeded-property-tested by *.test.ts (node --test at
// check), wrapper-link-checked at installCheck, and integration-tested
// against real Servarr daemons in modules/arr/test.nix (arr-vm). Not
// formally verified.

import { mock } from "node:test";

import type { OverlayTargets } from "./seerr-overlay.ts";
import type { Targets } from "./targets.ts";

import { asRecords, isRecord } from "../ts-lib/guards.ts";
import { withCleanup } from "../ts-lib/outcome.ts";
import { isApiKeyField } from "./fields.ts";
import { type Client } from "./servarr.ts";

export const testTargets = {
  apps: {
    lidarr: {
      apiVersion: "v1",
      category: "music",
      categoryField: "musicCategory",
      mediaManagement: {
        autoUnmonitorPreviouslyDownloadedTracks: true,
        copyUsingHardlinks: true,
        deleteEmptyFolders: true,
      },
      metadataProfiles: [
        {
          name: "Standard",
          primaryAlbumTypes: ["Album", "EP"],
          releaseStatuses: ["Official"],
          secondaryAlbumTypes: [
            "Studio",
            "Live",
            "Compilation",
            "Soundtrack",
            "Remix",
            "Demo",
            "Mixtape/Street",
          ],
        },
      ],
      naming: {
        artistFolderFormat: "{Artist Name}",
        multiDiscTrackFormat:
          "{Album Title} ({Release Year})/{Medium Format} {medium:00}/{Artist Name} - {Album Title} - {track:00} - {Track Title}",
        renameTracks: true,
        replaceIllegalCharacters: true,
        standardTrackFormat:
          "{Album Title} ({Release Year})/{Artist Name} - {Album Title} - {track:00} - {Track Title}",
      },
      qualityProfiles: [
        {
          allowed: [
            "FLAC 24bit",
            "ALAC 24bit",
            "FLAC",
            "ALAC",
            "MP3-320",
            "MP3-VBR-V0",
            "AAC-320",
            "AAC-VBR",
          ],
          cutoff: "FLAC",
          name: "All-in-One",
          upgradeAllowed: true,
        },
      ],
      rootFolder: "/persist/media/music",
      url: "http://10.42.0.2:24686",
    },
    radarr: {
      apiVersion: "v3",
      category: "radarr",
      categoryField: "movieCategory",
      mediaManagement: {
        autoUnmonitorPreviouslyDownloadedMovies: true,
        copyUsingHardlinks: true,
        deleteEmptyFolders: true,
      },
      rootFolder: "/persist/media/movies",
      url: "http://127.0.0.1:24878",
    },
    readarr: {
      apiVersion: "v1",
      category: "readarr",
      categoryField: "musicCategory",
      mediaManagement: {
        autoUnmonitorPreviouslyDownloadedBooks: true,
        copyUsingHardlinks: true,
        deleteEmptyFolders: true,
      },
      metadataProfiles: [
        {
          allowedLanguages: "eng, por, null",
          ignored: [],
          minPages: 0,
          minPopularity: 10,
          name: "Standard",
          skipMissingDate: true,
          skipMissingIsbn: false,
          skipPartsAndSets: true,
          skipSeriesSecondary: false,
        },
      ],
      naming: {
        authorFolderFormat: "{Author Name}",
        renameBooks: true,
        replaceIllegalCharacters: true,
        standardBookFormat:
          "{Book Title} ({Release Year})/{Author Name} - {Book Title}{ (PartNumber)}",
      },
      qualityProfiles: [
        {
          allowed: ["EPUB", "AZW3", "MOBI", "PDF"],
          cutoff: "EPUB",
          name: "eBook",
          upgradeAllowed: true,
        },
        {
          allowed: ["FLAC", "M4B", "MP3"],
          cutoff: "M4B",
          name: "Spoken",
          upgradeAllowed: true,
        },
      ],
      rootFolder: "/persist/media/books",
      url: "http://127.0.0.1:24787",
    },
    sonarr: {
      apiVersion: "v3",
      category: "tv-sonarr",
      categoryField: "tvCategory",
      mediaManagement: {
        autoUnmonitorPreviouslyDownloadedEpisodes: true,
        copyUsingHardlinks: true,
        deleteEmptyFolders: true,
      },
      rootFolder: "/persist/media/tv",
      url: "http://127.0.0.1:24989",
    },
  },
  flaresolverrUrl: "http://127.0.0.1:24191/",
  prowlarrDomain: "prowlarr.example.invalid",
  prowlarrIndexers: [
    {
      fields: {
        apiPath: "/api",
        baseUrl: "http://127.0.0.1:24333/torznab",
      },
      flaresolverr: false,
      implementation: "Torznab",
      name: "BitMagnet",
      required: true,
      schemaName: "Generic Torznab",
    },
    {
      definitionName: "torrent-indexer",
      flaresolverr: false,
      implementation: "Cardigann",
      name: "Torrent-Indexer BR",
      required: true,
    },
    {
      definitionName: "extto",
      flaresolverr: true,
      implementation: "Cardigann",
      name: "EXT Torrents",
      required: true,
    },
    {
      flaresolverr: true,
      implementation: "Knaben",
      name: "Knaben",
      required: true,
    },
    {
      definitionName: "1337x",
      flaresolverr: true,
      implementation: "Cardigann",
      name: "1337x",
      required: false,
    },
    {
      definitionName: "yts",
      flaresolverr: true,
      implementation: "Cardigann",
      name: "YTS",
      required: false,
    },
  ],
  prowlarrUrl: "http://127.0.0.1:24696",
  qbittorrent: {
    host: "127.0.0.1",
    port: 24_080,
    urlBase: "",
    useSsl: false,
  },
  removedProwlarrIndexers: ["eztv", "eztvl", "ebookbay", "filemood"],
} satisfies Targets;

export const seerrTestTargets: OverlayTargets = {
  jellyfin: {
    ip: "127.0.0.1",
    port: 24_096,
    urlBase: "",
    useSsl: false,
  },
  radarr: {
    baseUrl: "",
    hostname: "127.0.0.1",
    port: 24_878,
    useSsl: false,
  },
  sonarr: {
    baseUrl: "",
    hostname: "127.0.0.1",
    port: 24_989,
    useSsl: false,
  },
};

const putCollectionItem = (
  store: Map<string, Record<string, unknown>[]>,
  clean: string,
  payload: unknown,
): Record<string, unknown> => {
  const separator = clean.indexOf("/");
  const collection = clean.slice(0, separator);
  const itemId = clean.slice(separator + 1);
  const list = store.get(collection) ?? [];
  const index = list.findIndex((entry) => String(entry["id"]) === itemId);

  if (index === -1) {
    throw new Error(`missing ${clean}`);
  }

  const masked = structuredClone(payload);

  if (isRecord(masked)) {
    const fields = asRecords(masked["fields"]);

    for (const field of fields) {
      if (isApiKeyField(field)) {
        field["value"] = "********";
      }
    }
  }

  list[index] = masked as Record<string, unknown>;
  return structuredClone(masked as Record<string, unknown>);
};

const findSingletonKey = (
  singletons: ReadonlyMap<string, Record<string, unknown>>,
  clean: string,
): string | undefined => {
  for (const key of singletons.keys()) {
    if (clean === key || clean.startsWith(`${key}/`)) return key;
  }

  return undefined;
};

// In-memory Servarr transport: GETs deep-copy the fixture store, writes are
// journaled, and PUTs mask apiKey fields exactly like the live APIs.
export class FakeClient implements Client {
  seq = 100;
  singletons: Map<string, Record<string, unknown>>;
  store: Map<string, Record<string, unknown>[]>;
  writes: { method: string; path: string; payload: unknown }[] = [];

  constructor(
    store: Record<string, Record<string, unknown>[]>,
    singletons: Record<string, Record<string, unknown>> = {},
  ) {
    this.store = new Map(Object.entries(store));
    this.singletons = new Map(Object.entries(singletons));
  }

  async req(
    method: string,
    requestPath: string,
    payload?: unknown,
  ): Promise<unknown> {
    const clean = requestPath.split("?", 1)[0] ?? requestPath;

    if (method === "GET") {
      const singleton = this.singletons.get(clean);
      return structuredClone(
        singleton === undefined ? (this.store.get(clean) ?? []) : singleton,
      );
    }

    this.writes.push({
      method,
      path: clean,
      payload: structuredClone(payload),
    });

    if (method === "POST") {
      this.seq += 1;
      const record = structuredClone(payload);

      if (!isRecord(record)) {
        throw new TypeError("FakeClient POST payload must be an object");
      }

      const item: Record<string, unknown> = { ...record, id: this.seq };
      const list = this.store.get(clean) ?? [];
      list.push(item);
      this.store.set(clean, list);
      return structuredClone(item);
    }

    if (method === "DELETE") {
      const separator = clean.indexOf("/");
      const collection = clean.slice(0, separator);
      const itemId = clean.slice(separator + 1);
      this.store.set(
        collection,
        (this.store.get(collection) ?? []).filter(
          (entry) => String(entry["id"]) !== itemId,
        ),
      );
      return {};
    }

    const singletonKey = findSingletonKey(this.singletons, clean);

    if (singletonKey !== undefined) {
      const record = structuredClone(payload);

      if (!isRecord(record)) {
        throw new TypeError("FakeClient PUT payload must be an object");
      }

      this.singletons.set(singletonKey, record);
      return structuredClone(record);
    }

    return putCollectionItem(this.store, clean, payload);
  }
}

export const captureLogs = async <T>(
  body: () => Promise<T>,
): Promise<{ lines: string[]; result: T }> => {
  const lines: string[] = [];

  const log = mock.method(console, "log", (...arguments_: unknown[]) => {
    lines.push(arguments_.map(String).join(" "));
  });

  return await withCleanup(
    async () => ({ lines, result: await body() }),
    () => {
      log.mock.restore();
    },
  );
};
