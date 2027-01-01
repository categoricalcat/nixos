// Local loopback test servers speak HTTP on 127.0.0.1.

// End-to-end subprocess tests for media-audit.ts and media-rm.ts against
// real hardlinked temp directories and loopback HTTP stubs for qBittorrent,
// Radarr, and Seerr.

import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import {
  existsSync,
  linkSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  renameSync,
  rmSync,
  statfsSync,
  writeFileSync,
} from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { setTimeout as delay } from "node:timers/promises";
import { promisify } from "node:util";

import { fromPromise, Result } from "../ts-lib/outcome.ts";
import { requestStats, subtitleCounts } from "./media-audit.ts";
import { parseMediaCliConfig, pressureAction } from "./media-io.ts";
import {
  lookupSeerrPages,
  recoveryReport,
  verifyManifest,
} from "./media-rm.ts";

const execFileAsync = promisify(execFile);
const auditScript = path.join(import.meta.dirname, "media-audit.ts");

const pressureScript = path.join(import.meta.dirname, "media-io.ts");
const rmScript = path.join(import.meta.dirname, "media-rm.ts");

interface RecordedCall {
  body: string;
  method: string;
  url: string;
}

const startStubServer = async (
  handler: (
    request: http.IncomingMessage,
    body: string,
    response: http.ServerResponse,
  ) => void,
): Promise<{
  calls: RecordedCall[];
  close: () => Promise<void>;
  url: string;
}> => {
  const calls: RecordedCall[] = [];

  const server = http.createServer((request, response) => {
    const chunks: Buffer[] = [];
    request.on("data", (chunk: Buffer) => {
      chunks.push(chunk);
    });
    request.on("end", () => {
      const body = Buffer.concat(chunks).toString("utf8");
      calls.push({
        body,
        method: request.method ?? "GET",
        url: request.url ?? "/",
      });
      handler(request, body, response);
    });
  });

  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const address = server.address();
  assert.ok(address !== null && typeof address === "object");

  return {
    calls,
    close: () =>
      new Promise<void>((resolve, reject) =>
        server.close((error) => {
          if (error) reject(error);
          else resolve();
        }),
      ),
    url: `http://127.0.0.1:${String(address.port)}`,
  };
};

const runCli = async (
  script: string,
  arguments_: readonly string[],
  extraEnvironment: Record<string, string> = {},
): Promise<{ code: number; stderr: string; stdout: string }> => {
  const outcome = await fromPromise(
    execFileAsync(process.execPath, [script, ...arguments_], {
      env: {
        ...process.env,
        XDG_STATE_HOME: path.dirname(arguments_[0]!),
        ...extraEnvironment,
      },
    }),
  );

  if (Result.isSuccess(outcome)) {
    return {
      code: 0,
      stderr: outcome.success.stderr,
      stdout: outcome.success.stdout,
    };
  }

  const record = outcome.failure as {
    code?: number;
    stderr?: string;
    stdout?: string;
  };

  return {
    code: typeof record.code === "number" ? record.code : 1,
    stderr: record.stderr ?? "",
    stdout: record.stdout ?? "",
  };
};

test("media config normalizes paths and rejects incomplete or unknown endpoints", () => {
  const app = {
    apiKeyFile: "/fixture/key",
    apiVersion: "v3",
    itemEndpoint: "movie",
    rootFolder: "/media/./movies/",
    url: "https://movies.invalid///",
  };

  const raw = {
    apps: { radarr: app },
    downloadsCompleteDir: "/downloads/done/",
    downloadsSoulseekDir: "/downloads/music/",
    libraries: [{ name: "movies", path: app.rootFolder }],
    mediaDir: "/media/",
    qbittorrentUrl: "https://queue.invalid/",
  };

  const parsed = parseMediaCliConfig(raw);
  assert.equal(parsed.apps["radarr"]?.url, "https://movies.invalid");
  assert.equal(parsed.apps["radarr"]?.rootFolder, "/media/movies");
  assert.equal(parsed.libraries[0]?.path, "/media/movies");
  assert.equal(parsed.qbittorrentUrl, "https://queue.invalid");
  assert.throws(
    () => parseMediaCliConfig({ ...raw, apps: {} }),
    /missing apps/,
  );
  assert.throws(
    () => parseMediaCliConfig({ ...raw, libraries: [] }),
    /libraries/,
  );
  assert.throws(
    () =>
      parseMediaCliConfig({
        ...raw,
        apps: { radarr: { ...app, itemEndpoint: "other" } },
      }),
    /itemEndpoint/,
  );
});

test("media-audit and media-rm enforce dry-run, apply, shared-torrent protection, and orphan cleanup", async (t) => {
  const work = mkdtempSync(path.join(os.tmpdir(), "arr-media-cli-"));
  t.after(() => rmSync(work, { force: true, recursive: true }));

  const mediaDirectory = path.join(work, "media");
  const completeDirectory = path.join(mediaDirectory, "downloads", "complete");
  const soulseekDirectory = path.join(mediaDirectory, "downloads", "soulseek");
  const moviesDirectory = path.join(mediaDirectory, "movies");
  const tvDirectory = path.join(mediaDirectory, "tv");

  for (const directory of [
    path.join(completeDirectory, "MovieOne"),
    path.join(completeDirectory, "SharedPack"),
    path.join(completeDirectory, "OrphanRelease"),
    path.join(soulseekDirectory, "failed_imports", "BadAlbum"),
    path.join(moviesDirectory, "Movie One (2025)"),
    path.join(tvDirectory, "Show Alpha"),
    path.join(tvDirectory, "Show Beta"),
  ]) {
    mkdirSync(directory, { recursive: true });
  }

  // Real hardlinks on tmpfs/ext4
  const dlMovie = path.join(completeDirectory, "MovieOne", "movie.mkv");

  const libraryMovie = path.join(
    moviesDirectory,
    "Movie One (2025)",
    "movie.mkv",
  );

  writeFileSync(dlMovie, Buffer.alloc(16_384, 1));
  linkSync(dlMovie, libraryMovie);

  const dlSharedA = path.join(completeDirectory, "SharedPack", "a.mkv");
  const dlSharedB = path.join(completeDirectory, "SharedPack", "b.mkv");
  writeFileSync(dlSharedA, Buffer.alloc(8192, 2));
  writeFileSync(dlSharedB, Buffer.alloc(8192, 3));
  linkSync(dlSharedA, path.join(tvDirectory, "Show Alpha", "a.mkv"));
  linkSync(dlSharedB, path.join(tvDirectory, "Show Beta", "b.mkv"));

  const dlOrphan = path.join(completeDirectory, "OrphanRelease", "orphan.mkv");
  writeFileSync(dlOrphan, Buffer.alloc(32_768, 4));
  writeFileSync(
    path.join(soulseekDirectory, "failed_imports", "BadAlbum", "01.flac"),
    Buffer.alloc(4096, 5),
  );

  const radarrKeyPath = path.join(work, "radarr.key");
  const sonarrKeyPath = path.join(work, "sonarr.key");
  const seerrSettingsPath = path.join(work, "seerr-settings.json");
  writeFileSync(radarrKeyPath, "radarr-secret\n");
  writeFileSync(sonarrKeyPath, "sonarr-secret\n");
  writeFileSync(
    seerrSettingsPath,
    JSON.stringify({ main: { apiKey: "seerr-secret" } }),
  );

  const torrents = [
    {
      amount_left: 0,
      category: "radarr",
      content_path: path.join(completeDirectory, "MovieOne"),
      hash: "aaaa1111bbbb2222",
      name: "MovieOne",
      ratio: 3.1,
      size: 16_384,
      state: "stalledUP",
    },
    {
      amount_left: 0,
      category: "tv-sonarr",
      content_path: path.join(completeDirectory, "SharedPack"),
      hash: "cccc3333dddd4444",
      name: "SharedPack",
      ratio: 1.5,
      size: 16_384,
      state: "stalledUP",
    },
    {
      amount_left: 0,
      category: "",
      content_path: path.join(completeDirectory, "OrphanRelease"),
      hash: "eeee5555ffff6666",
      name: "OrphanRelease",
      ratio: 5,
      size: 32_768,
      state: "stalledUP",
    },
  ];

  const qbt = await startStubServer((request, _body, response) => {
    if (request.url?.startsWith("/api/v2/torrents/files?")) {
      const movie = request.url.endsWith("aaaa1111bbbb2222");
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(
        JSON.stringify([
          {
            name: movie ? "MovieOne/movie.mkv" : "OrphanRelease/orphan.mkv",
            progress: 1,
            size: movie ? 16_384 : 32_768,
          },
        ]),
      );
      return;
    }

    if (request.url === "/api/v2/torrents/info") {
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(JSON.stringify(torrents));
      return;
    }

    if (
      request.url === "/api/v2/torrents/delete" &&
      request.method === "POST"
    ) {
      response.writeHead(200);
      response.end("ok");
      return;
    }

    response.writeHead(404);
    response.end();
  });

  t.after(() => qbt.close());

  const array = await startStubServer((request, _body, response) => {
    if (request.url === "/api/v3/movie" && request.method === "GET") {
      assert.equal(request.headers["x-api-key"], "radarr-secret");
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(
        JSON.stringify([
          {
            id: 42,
            path: path.join(moviesDirectory, "Movie One (2025)"),
            title: "Movie One",
            tmdbId: 9001,
          },
        ]),
      );
      return;
    }

    if (request.url === "/api/v3/series" && request.method === "GET") {
      assert.equal(request.headers["x-api-key"], "sonarr-secret");
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(
        JSON.stringify([
          {
            id: 77,
            path: path.join(tvDirectory, "Show Alpha"),
            title: "Show Alpha",
            tvdbId: 7701,
          },
        ]),
      );
      return;
    }

    if (request.method === "DELETE") {
      if (request.url?.startsWith("/api/v3/movie/")) rmSync(libraryMovie);
      response.writeHead(200);
      response.end("{}");
      return;
    }

    response.writeHead(404);
    response.end();
  });

  t.after(() => array.close());

  const seerr = await startStubServer((request, _body, response) => {
    assert.equal(request.headers["x-api-key"], "seerr-secret");

    if (request.url?.startsWith("/api/v1/media?") && request.method === "GET") {
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(
        JSON.stringify({
          pageInfo: { page: 1, pages: 1, pageSize: 100, results: 1 },
          results: [{ id: 88, mediaType: "movie", tmdbId: 9001 }],
        }),
      );
      return;
    }

    if (request.url === "/api/v1/media/88" && request.method === "DELETE") {
      response.writeHead(204);
      response.end();
      return;
    }

    response.writeHead(404);
    response.end();
  });

  t.after(() => seerr.close());

  const configPath = path.join(work, "config.json");
  writeFileSync(
    configPath,
    JSON.stringify({
      apps: {
        radarr: {
          apiKeyFile: radarrKeyPath,
          apiVersion: "v3",
          itemEndpoint: "movie",
          rootFolder: moviesDirectory,
          url: array.url,
        },
        sonarr: {
          apiKeyFile: sonarrKeyPath,
          apiVersion: "v3",
          itemEndpoint: "series",
          rootFolder: tvDirectory,
          url: array.url,
        },
      },
      downloadsCompleteDir: completeDirectory,
      downloadsSoulseekDir: soulseekDirectory,
      libraries: [
        { app: "radarr", name: "movies", path: moviesDirectory },
        { app: "sonarr", name: "tv", path: tvDirectory },
      ],
      mediaDir: mediaDirectory,
      qbittorrentUrl: qbt.url,
      seerr: {
        settingsPath: seerrSettingsPath,
        url: seerr.url,
      },
    }),
  );

  // 1. media-audit --json reports exact orphan and hardlink mapping.
  const audit = await runCli(auditScript, [configPath, "--json"]);
  assert.equal(audit.code, 0, audit.stderr);

  const parsedAudit = JSON.parse(audit.stdout) as {
    orphanTorrents: { hash: string }[];
    soulseek: { failedImportsBytes: number };
  };

  assert.deepEqual(
    parsedAudit.orphanTorrents.map((item) => item.hash),
    ["eeee5555ffff6666"],
  );
  assert.equal(parsedAudit.soulseek.failedImportsBytes, 4096);

  // 2. media-rm dry-run performs zero mutations.
  const movieTarget = path.join(moviesDirectory, "Movie One (2025)");
  const dryRun = await runCli(rmScript, [configPath, movieTarget]);
  assert.equal(dryRun.code, 0, dryRun.stderr);
  assert.match(dryRun.stdout, /DRY-RUN/);
  assert.match(dryRun.stdout, /aaaa1111/);
  assert.match(dryRun.stdout, /id=88 \(movie\)/);
  assert.equal(
    array.calls.filter((call) => call.method === "DELETE").length,
    0,
  );
  assert.equal(qbt.calls.filter((call) => call.method === "POST").length, 0);
  assert.equal(
    seerr.calls.filter((call) => call.method === "DELETE").length,
    0,
  );
  assert.ok(existsSync(libraryMovie));

  // 3. media-rm --apply deletes Arr movie, qBittorrent torrent, and Seerr entry.
  const applyRun = await runCli(rmScript, [configPath, movieTarget, "--apply"]);
  assert.equal(applyRun.code, 0, applyRun.stderr);
  assert.ok(
    array.calls.some(
      (call) =>
        call.method === "DELETE" &&
        call.url === "/api/v3/movie/42?deleteFiles=true",
    ),
  );
  assert.ok(
    qbt.calls.some(
      (call) =>
        call.method === "POST" &&
        call.url === "/api/v2/torrents/delete" &&
        call.body === "deleteFiles=true&hashes=aaaa1111bbbb2222",
    ),
  );
  assert.ok(
    seerr.calls.some(
      (call) => call.method === "DELETE" && call.url === "/api/v1/media/88",
    ),
  );

  // Reset the stub's fixture to test a separate linked case.
  linkSync(dlMovie, libraryMovie);
  // 4. Shared torrent is NEVER deleted when removing Show Alpha alone.
  qbt.calls.length = 0;

  const sharedRun = await runCli(rmScript, [
    configPath,
    path.join(tvDirectory, "Show Alpha"),
    "--apply",
  ]);

  assert.equal(sharedRun.code, 0, sharedRun.stderr);
  assert.match(sharedRun.stdout, /Shared torrents KEPT/);
  assert.equal(qbt.calls.filter((call) => call.method === "POST").length, 0);

  // 5. --orphan-torrent rejects linked torrent and deletes true orphan.
  const badOrphan = await runCli(rmScript, [
    configPath,
    "--orphan-torrent",
    "cccc3333",
    "--apply",
  ]);

  assert.equal(badOrphan.code, 1);
  assert.match(badOrphan.stderr, /non-orphan/);

  const goodOrphan = await runCli(rmScript, [
    configPath,
    "--orphan-torrent",
    "eeee5555",
    "--apply",
  ]);

  assert.equal(goodOrphan.code, 0, goodOrphan.stderr);
  assert.ok(
    qbt.calls.some(
      (call) =>
        call.method === "POST" &&
        call.body === "deleteFiles=true&hashes=eeee5555ffff6666",
    ),
  );
});

test("pressure controls preserve manual pauses and use a separate resume threshold", () => {
  assert.equal(pressureAction(1, 0, "downloading", false), undefined);
  assert.equal(pressureAction(99, 100, "downloading", false), "stop");
  assert.equal(pressureAction(124, 100, "stoppedDL", true), undefined);
  assert.equal(pressureAction(125, 100, "stoppedDL", false), undefined);
  assert.equal(pressureAction(125, 100, "stoppedDL", true), "start");
  assert.equal(pressureAction(1, 100, "uploading", false), undefined);
});

test("catalog metrics deduplicate streams, separate media types and retain first observation", () => {
  const pt = { Language: "por", Type: "Subtitle" };
  assert.deepEqual(
    subtitleCounts([
      { MediaStreams: [pt, pt, { Language: "eng", Type: "Subtitle" }] },
      {},
    ]),
    { eligible: 2, english: 1, portuguese: 1, unknown: 1 },
  );

  const request = {
    createdAt: new Date(1000).toISOString(),
    id: 1,
    media: { mediaType: "movie", status: 5, tmdbId: 2 },
    status: 2,
  };

  const movie = { ProviderIds: { Tmdb: "2" }, Type: "Movie" };

  const pending = requestStats(
    [request],
    [{ ...movie, Type: "Series" }],
    { since: 0 },
    2000,
  );

  assert.equal(pending.pending, 1);
  const done = requestStats([request], [movie], pending, 3000);
  assert.equal(done.seconds, 2);
  assert.equal(requestStats([request], [movie], done, 9000).seconds, 2);
  assert.equal(requestStats([request], [movie], {}, 3000).excluded, 1);
});

test("manifest requires exact files even for equal totals", async (t) => {
  const entry = { name: "a", progress: 1, size: 7 };

  const torrent = {
    amountLeft: 0,
    category: "",
    contentPath: "/done/a",
    hash: "abcdef12",
    name: "a",
    ratio: 0,
    size: 7,
    state: "stalledUP",
  };

  const snapshot = {
    downloadsCompleteDir: "/done",
    downloadsSoulseekDir: "/other",
    files: [{ dev: 1, ino: 1, nlink: 1, path: "/done/a", size: 7 }],
    libraries: [],
    torrents: [torrent],
  };

  const check = () => verifyManifest("http://localhost", snapshot, torrent);

  const mock = t.mock.method(globalThis, "fetch", async () =>
    Response.json([entry]),
  );

  await check();

  for (const change of [
    { name: "other" },
    { name: "../a" },
    { progress: 0.5 },
    { size: 8 },
  ]) {
    mock.mock.mockImplementation(async () =>
      Response.json([{ ...entry, ...change }]),
    );
    await assert.rejects(check);
  }
});

const page = (offset: number) =>
  Array.from({ length: 100 }, (_, index) => ({
    id: offset + index + 1,
    mediaType: "movie",
    tmdbId: offset + index + 1,
  }));

test("Seerr pagination reaches late matches and rejects uncertain absence", async () => {
  assert.equal(
    await lookupSeerrPages(
      async (offset) => ({ results: page(offset) }),
      "movie",
      10_001,
    ),
    10_001,
  );
  await assert.rejects(
    lookupSeerrPages(async () => ({ results: page(0) }), "movie", 10_001),
    /repeated/,
  );
  await assert.rejects(
    lookupSeerrPages(
      async () => ({ pageInfo: { results: 5 }, results: [] }),
      "movie",
      1,
    ),
    /incomplete/,
  );
  await assert.rejects(
    lookupSeerrPages(async () => ({ results: [null] }), "movie", 1),
    /invalid/,
  );
});
test("recovery separates interrupted effects from accepted steps without replay", () => {
  const s = {
    downloadsCompleteDir: "/done",
    downloadsSoulseekDir: "/other",
    files: [],
    libraries: [],
    torrents: [],
  };

  const rows: unknown[] = [
    { app: "radarr", hashes: ["abcdef01"], itemId: 1, seerrId: 7 },
  ];

  const accepted: string[] = [];

  for (const step of ["library", "torrents", "seerr"]) {
    rows.push({ pending: step });
    const report = recoveryReport(rows, s);
    assert.deepEqual(report.accepted, accepted);
    assert.equal(report.uncertain, step);
    assert.equal(report.torrents[0]?.status, "absent");
    rows.push({ accepted: step });
    accepted.push(step);
    assert.deepEqual(recoveryReport(rows, s).accepted, accepted);
  }
});

interface RemovalFixtureOptions {
  manifestSize?: number;
  onAfterRadarrDelete?: (downloadPath: string) => void;
  qbtDeleteStatus?: number;
  radarrDeleteStatus?: number;
  seerrDeleteStatus?: number;
  seerrGetStatus?: number;
  shouldWriteSeerrSettings?: boolean;
}

const setupRemovalFixture = async (
  t: test.TestContext,
  options: RemovalFixtureOptions = {},
) => {
  const work = mkdtempSync(path.join(os.tmpdir(), "arr-rm-fault-"));
  t.after(() => rmSync(work, { force: true, recursive: true }));

  const mediaDirectory = path.join(work, "media");
  const completeDirectory = path.join(mediaDirectory, "downloads", "complete");
  const soulseekDirectory = path.join(mediaDirectory, "downloads", "soulseek");
  const moviesDirectory = path.join(mediaDirectory, "movies");
  const targetDirectory = path.join(moviesDirectory, "Movie One (2025)");
  const torrentDirectory = path.join(completeDirectory, "MovieOne");

  for (const directory of [
    torrentDirectory,
    soulseekDirectory,
    targetDirectory,
  ]) {
    mkdirSync(directory, { recursive: true });
  }

  const downloadFile = path.join(torrentDirectory, "movie.mkv");
  const libraryFile = path.join(targetDirectory, "movie.mkv");
  writeFileSync(downloadFile, Buffer.alloc(16_384, 1));
  linkSync(downloadFile, libraryFile);

  const radarrKeyPath = path.join(work, "radarr.key");
  const seerrSettingsPath = path.join(work, "seerr-settings.json");
  writeFileSync(radarrKeyPath, "radarr-secret\n");

  if (options.shouldWriteSeerrSettings !== false) {
    writeFileSync(
      seerrSettingsPath,
      JSON.stringify({ main: { apiKey: "seerr-secret" } }),
    );
  }

  const state = {
    isTorrentPresent: true,
    qbtDeleteStatus: options.qbtDeleteStatus ?? 200,
    radarrDeleteStatus: options.radarrDeleteStatus ?? 200,
    seerrDeleteStatus: options.seerrDeleteStatus ?? 204,
    seerrGetStatus: options.seerrGetStatus ?? 200,
  };

  const qbt = await startStubServer((request, _body, response) => {
    if (request.url?.startsWith("/api/v2/torrents/files?")) {
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(
        JSON.stringify([
          {
            name: "MovieOne/movie.mkv",
            progress: 1,
            size: options.manifestSize ?? 16_384,
          },
        ]),
      );
      return;
    }

    if (request.url === "/api/v2/torrents/info") {
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(
        JSON.stringify(
          state.isTorrentPresent
            ? [
                {
                  amount_left: 0,
                  category: "radarr",
                  content_path: torrentDirectory,
                  hash: "aaaa1111bbbb2222",
                  name: "MovieOne",
                  ratio: 3.1,
                  size: 16_384,
                  state: "stalledUP",
                },
              ]
            : [],
        ),
      );
      return;
    }

    if (
      request.url === "/api/v2/torrents/delete" &&
      request.method === "POST"
    ) {
      if (state.qbtDeleteStatus >= 400) {
        response.writeHead(state.qbtDeleteStatus);
        response.end("fail");
        return;
      }

      state.isTorrentPresent = false;
      rmSync(torrentDirectory, { force: true, recursive: true });
      response.writeHead(200);
      response.end("ok");
      return;
    }

    response.writeHead(404);
    response.end();
  });

  t.after(() => qbt.close());

  const radarr = await startStubServer((request, _body, response) => {
    if (request.url === "/api/v3/movie" && request.method === "GET") {
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(
        JSON.stringify([
          {
            id: 42,
            path: targetDirectory,
            title: "Movie One",
            tmdbId: 9001,
          },
        ]),
      );
      return;
    }

    if (request.method === "DELETE") {
      if (state.radarrDeleteStatus >= 400) {
        response.writeHead(state.radarrDeleteStatus);
        response.end("fail");
        return;
      }

      rmSync(libraryFile, { force: true });
      options.onAfterRadarrDelete?.(downloadFile);
      response.writeHead(200);
      response.end("{}");
      return;
    }

    response.writeHead(404);
    response.end();
  });

  t.after(() => radarr.close());

  const seerr = await startStubServer((request, _body, response) => {
    if (state.seerrGetStatus >= 400 && request.method === "GET") {
      response.writeHead(state.seerrGetStatus);
      response.end("fail");
      return;
    }

    if (request.url?.startsWith("/api/v1/media?") && request.method === "GET") {
      response.writeHead(200, { "Content-Type": "application/json" });
      response.end(
        JSON.stringify({
          pageInfo: { page: 1, pages: 1, pageSize: 100, results: 1 },
          results: [{ id: 88, mediaType: "movie", tmdbId: 9001 }],
        }),
      );
      return;
    }

    if (request.url === "/api/v1/media/88" && request.method === "DELETE") {
      if (state.seerrDeleteStatus >= 400) {
        response.writeHead(state.seerrDeleteStatus);
        response.end("fail");
        return;
      }

      response.writeHead(204);
      response.end();
      return;
    }

    response.writeHead(404);
    response.end();
  });

  t.after(() => seerr.close());

  const configPath = path.join(work, "config.json");
  writeFileSync(
    configPath,
    JSON.stringify({
      apps: {
        radarr: {
          apiKeyFile: radarrKeyPath,
          apiVersion: "v3",
          itemEndpoint: "movie",
          rootFolder: moviesDirectory,
          url: radarr.url,
        },
      },
      downloadsCompleteDir: completeDirectory,
      downloadsSoulseekDir: soulseekDirectory,
      libraries: [{ app: "radarr", name: "movies", path: moviesDirectory }],
      mediaDir: mediaDirectory,
      qbittorrentUrl: qbt.url,
      seerr: { settingsPath: seerrSettingsPath, url: seerr.url },
    }),
  );

  return { configPath, qbt, radarr, seerr, targetDirectory };
};

test("media-rm --no-seerr skips Seerr errors and absent settings", async (t) => {
  const failing = await setupRemovalFixture(t, { seerrGetStatus: 500 });

  const run1 = await runCli(rmScript, [
    failing.configPath,
    failing.targetDirectory,
    "--apply",
    "--no-seerr",
  ]);

  assert.equal(run1.code, 0, run1.stderr);
  assert.equal(failing.seerr.calls.length, 0);
  assert.equal(
    failing.radarr.calls.filter((call) => call.method === "DELETE").length,
    1,
  );
  assert.equal(
    failing.qbt.calls.filter((call) => call.method === "POST").length,
    1,
  );

  const absent = await setupRemovalFixture(t, {
    shouldWriteSeerrSettings: false,
  });

  const run2 = await runCli(rmScript, [
    absent.configPath,
    absent.targetDirectory,
    "--apply",
    "--no-seerr",
  ]);

  assert.equal(run2.code, 0, run2.stderr);
  assert.equal(absent.seerr.calls.length, 0);
});

const extractJournalName = (stdout: string) => {
  const matched = /Removal record: (.+)$/m.exec(stdout);
  assert.ok(matched !== null && matched[1] !== undefined);
  return path.basename(matched[1].trim());
};

test("media-rm preflight manifest, fault injection recovery, and mid-run content guard fail closed", async (t) => {
  // 1. Preflight verifyManifest mismatch aborts with zero mutations.
  const mismatch = await setupRemovalFixture(t, { manifestSize: 9999 });

  const blocked = await runCli(rmScript, [
    mismatch.configPath,
    mismatch.targetDirectory,
    "--apply",
  ]);

  assert.notEqual(blocked.code, 0);
  assert.match(blocked.stderr, /torrent file identity mismatch/);
  assert.equal(
    mismatch.radarr.calls.filter((call) => call.method === "DELETE").length,
    0,
  );
  assert.equal(
    mismatch.qbt.calls.filter((call) => call.method === "POST").length,
    0,
  );
  assert.equal(
    mismatch.seerr.calls.filter((call) => call.method === "DELETE").length,
    0,
  );

  // 2. Three fault-injection stages and read-only --recover inspection.
  for (const scenario of [
    {
      expectedAccepted: [],
      expectedStatus: "protected or incomplete",
      expectedUncertain: "library",
      options: { radarrDeleteStatus: 500 },
    },
    {
      expectedAccepted: ["library"],
      expectedStatus: "review fresh dry-run",
      expectedUncertain: "torrents",
      options: { qbtDeleteStatus: 500 },
    },
    {
      expectedAccepted: ["library", "torrents"],
      expectedStatus: "absent",
      expectedUncertain: "seerr",
      options: { seerrDeleteStatus: 500 },
    },
  ]) {
    const fixture = await setupRemovalFixture(t, scenario.options);

    const failedRun = await runCli(rmScript, [
      fixture.configPath,
      fixture.targetDirectory,
      "--apply",
    ]);

    assert.notEqual(failedRun.code, 0);
    const journalName = extractJournalName(failedRun.stdout);
    fixture.radarr.calls.length = 0;
    fixture.qbt.calls.length = 0;
    fixture.seerr.calls.length = 0;

    const recover = await runCli(rmScript, [
      fixture.configPath,
      "--recover",
      journalName,
    ]);

    assert.equal(recover.code, 0, recover.stderr);

    const report = JSON.parse(recover.stdout) as {
      accepted: string[];
      torrents: { status: string }[];
      uncertain: string;
    };

    assert.deepEqual(report.accepted, scenario.expectedAccepted);
    assert.equal(report.uncertain, scenario.expectedUncertain);
    assert.equal(report.torrents[0]?.status, scenario.expectedStatus);
    assert.equal(
      [
        ...fixture.radarr.calls,
        ...fixture.qbt.calls,
        ...fixture.seerr.calls,
      ].filter((call) => call.method !== "GET").length,
      0,
    );
  }

  // 3. Path-traversal journal name fails closed.
  const escaped = await runCli(rmScript, [
    mismatch.configPath,
    "--recover",
    "../escape.jsonl",
  ]);

  assert.notEqual(escaped.code, 0);

  // 4. Mid-run inode replacement after Radarr delete stops before qBittorrent delete.
  const tampered = await setupRemovalFixture(t, {
    onAfterRadarrDelete: (downloadPath) => {
      const temporaryPath = `${downloadPath}.swap`;
      writeFileSync(temporaryPath, Buffer.alloc(16_384, 9));
      renameSync(temporaryPath, downloadPath);
    },
  });

  const stopped = await runCli(rmScript, [
    tampered.configPath,
    tampered.targetDirectory,
    "--apply",
  ]);

  assert.notEqual(stopped.code, 0);
  assert.match(stopped.stderr, /removal identity changed, stopping/);
  assert.equal(
    tampered.qbt.calls.filter((call) => call.method === "POST").length,
    0,
  );
  assert.equal(
    tampered.seerr.calls.filter((call) => call.method === "DELETE").length,
    0,
  );
});

const parseMetric = (stdout: string, name: string) => {
  const escaped = name.replaceAll(/[.*+?^${}()|[\]\\]/g, String.raw`\$&`);
  const matched = new RegExp(`^${escaped} (.+)$`, "m").exec(stdout);
  assert.ok(
    matched !== null && matched[1] !== undefined,
    `missing ${name} in ${JSON.stringify(stdout)}`,
  );

  const value = Number(matched[1]);

  assert.ok(
    Number.isFinite(value),
    `invalid metric ${name}=${JSON.stringify(matched[1])} in ${JSON.stringify(stdout)}`,
  );
  return value;
};

test("media-audit --catalog tracks two-poll latency, subtitle counts, and fails closed", async (t) => {
  const work = mkdtempSync(path.join(os.tmpdir(), "arr-catalog-cli-"));
  t.after(() => rmSync(work, { force: true, recursive: true }));

  const stateDirectory = path.join(work, "state");
  const credentialsDirectory = path.join(work, "creds");
  const mediaDirectory = path.join(work, "media");
  mkdirSync(stateDirectory, { recursive: true });
  mkdirSync(credentialsDirectory, { recursive: true });
  mkdirSync(path.join(mediaDirectory, "downloads", "complete"), {
    recursive: true,
  });
  mkdirSync(path.join(mediaDirectory, "downloads", "soulseek"), {
    recursive: true,
  });
  mkdirSync(path.join(mediaDirectory, "movies"), { recursive: true });

  const radarrKey = path.join(work, "radarr.key");
  writeFileSync(radarrKey, "unused\n");
  writeFileSync(
    path.join(credentialsDirectory, "seerr"),
    JSON.stringify({ main: { apiKey: "seerr-secret" } }),
  );
  writeFileSync(path.join(credentialsDirectory, "jellyfin"), "jf-secret\n");

  const mode = {
    jellyfin: "base" as "base" | "dup" | "http500" | "imported",
    requests: [] as Record<string, unknown>[],
    seerrMismatch: false,
  };

  const baseJellyfinItems = [
    {
      Id: "m1",
      MediaStreams: [
        { Language: "por", Type: "Subtitle" },
        { Language: "por", Type: "Subtitle" },
        { Language: "eng", Type: "Subtitle" },
      ],
      ProviderIds: { Tmdb: "11" },
      Type: "Movie",
    },
    {
      Id: "e1",
      MediaStreams: [{ Language: "en", Type: "Subtitle" }],
      Type: "Episode",
    },
    { Id: "e2", Type: "Episode" },
    { Id: "s1", ProviderIds: { Tmdb: "22" }, Type: "Series" },
  ];

  const jellyfin = await startStubServer((request, _body, response) => {
    assert.equal(
      request.headers.authorization,
      'MediaBrowser Client="arr-catalog", Device="nixos", DeviceId="arr-catalog", Version="1.0.0", Token="jf-secret"',
    );

    if (mode.jellyfin === "http500") {
      response.writeHead(500);
      response.end("error");
      return;
    }

    const itemsByMode = {
      base: baseJellyfinItems,
      dup: [baseJellyfinItems[0], baseJellyfinItems[0]],
      http500: [],
      imported: [
        ...baseJellyfinItems,
        {
          Id: "m2",
          MediaStreams: [],
          ProviderIds: { Tmdb: "101" },
          Type: "Movie",
        },
      ],
    };

    const items = itemsByMode[mode.jellyfin];

    response.writeHead(200, { "Content-Type": "application/json" });
    response.end(
      JSON.stringify({
        Items: items,
        TotalRecordCount: items.length,
      }),
    );
  });

  t.after(() => jellyfin.close());

  const seerr = await startStubServer((request, _body, response) => {
    assert.equal(request.headers["x-api-key"], "seerr-secret");

    const skip = Number(
      new URL(request.url ?? "/", "http://127.0.0.1").searchParams.get(
        "skip",
      ) ?? "0",
    );

    const results = skip === 0 ? mode.requests : [];

    response.writeHead(200, { "Content-Type": "application/json" });
    response.end(
      JSON.stringify({
        pageInfo: { results: mode.seerrMismatch ? 5 : mode.requests.length },
        results,
      }),
    );
  });

  t.after(() => seerr.close());

  const configPath = path.join(work, "config.json");
  writeFileSync(
    configPath,
    JSON.stringify({
      apps: {
        radarr: {
          apiKeyFile: radarrKey,
          apiVersion: "v3",
          itemEndpoint: "movie",
          rootFolder: path.join(mediaDirectory, "movies"),
          url: "http://127.0.0.1:9",
        },
      },
      downloadsCompleteDir: path.join(mediaDirectory, "downloads", "complete"),
      downloadsSoulseekDir: path.join(mediaDirectory, "downloads", "soulseek"),
      libraries: [
        {
          app: "radarr",
          name: "movies",
          path: path.join(mediaDirectory, "movies"),
        },
      ],
      mediaDir: mediaDirectory,
      qbittorrentUrl: "http://127.0.0.1:9",
      seerr: { settingsPath: "/unused/settings.json", url: seerr.url },
    }),
  );

  const port = String(new URL(jellyfin.url).port);

  const environment = {
    CREDENTIALS_DIRECTORY: credentialsDirectory,
    STATE_DIRECTORY: stateDirectory,
  };

  // Poll 1: initializes since window and checks subtitle metrics.
  const poll1 = await runCli(
    auditScript,
    [configPath, "--catalog", port],
    environment,
  );

  assert.equal(poll1.code, 0, poll1.stderr);
  assert.equal(parseMetric(poll1.stdout, "arr_requests_observed"), 0);
  assert.equal(
    parseMetric(poll1.stdout, 'arr_subtitle_items{kind="eligible"}'),
    3,
  );
  assert.equal(
    parseMetric(poll1.stdout, 'arr_subtitle_items{kind="english"}'),
    2,
  );
  assert.equal(
    parseMetric(poll1.stdout, 'arr_subtitle_items{kind="portuguese"}'),
    1,
  );
  assert.equal(
    parseMetric(poll1.stdout, 'arr_subtitle_items{kind="unknown"}'),
    1,
  );

  await delay(20);
  mode.requests.push({
    createdAt: new Date().toISOString(),
    id: 501,
    media: { mediaType: "movie", status: 5, tmdbId: 101 },
    status: 2,
  });
  await delay(20);

  // Poll 2: request present in Seerr, not yet in Jellyfin -> pending.
  const poll2 = await runCli(
    auditScript,
    [configPath, "--catalog", port],
    environment,
  );

  assert.equal(poll2.code, 0, poll2.stderr);
  assert.equal(parseMetric(poll2.stdout, "arr_requests_pending"), 1);
  assert.equal(parseMetric(poll2.stdout, "arr_requests_observed"), 0);

  await delay(20);
  mode.jellyfin = "imported";

  // Poll 3: request now present in Jellyfin -> observed latency recorded.
  const poll3 = await runCli(
    auditScript,
    [configPath, "--catalog", port],
    environment,
  );

  assert.equal(poll3.code, 0, poll3.stderr);
  assert.equal(parseMetric(poll3.stdout, "arr_requests_pending"), 0);
  assert.equal(parseMetric(poll3.stdout, "arr_requests_observed"), 1);

  const seconds3 = parseMetric(
    poll3.stdout,
    "arr_requests_observed_seconds_sum",
  );

  assert.ok(seconds3 > 0);

  await delay(20);

  // Poll 4: latency stays frozen to first observation.
  const poll4 = await runCli(
    auditScript,
    [configPath, "--catalog", port],
    environment,
  );

  assert.equal(poll4.code, 0, poll4.stderr);
  assert.equal(
    parseMetric(poll4.stdout, "arr_requests_observed_seconds_sum"),
    seconds3,
  );

  // Negative fail-closed cases.
  mode.jellyfin = "http500";

  const fail500 = await runCli(
    auditScript,
    [configPath, "--catalog", port],
    environment,
  );

  assert.notEqual(fail500.code, 0);
  assert.match(fail500.stderr, /catalog HTTP 500/);

  mode.jellyfin = "dup";

  const failDup = await runCli(
    auditScript,
    [configPath, "--catalog", port],
    environment,
  );

  assert.notEqual(failDup.code, 0);
  assert.match(failDup.stderr, /ambiguous catalog page/);

  mode.jellyfin = "imported";
  mode.seerrMismatch = true;

  const failMismatch = await runCli(
    auditScript,
    [configPath, "--catalog", port],
    environment,
  );

  assert.notEqual(failMismatch.code, 0);
  assert.match(failMismatch.stderr, /catalog changed/);
});

test("arr-pressure enforces hysteresis, preserves manual pauses, and fails closed", async (testContext) => {
  const { createServer } = await import("node:http");
  const { tmpdir } = await import("node:os");
  const root = mkdtempSync(path.join(tmpdir(), "arr-pressure-cli-"));

  testContext.after(() => {
    rmSync(root, { force: true, recursive: true });
  });

  const stateDirectory = path.join(root, "state");

  mkdirSync(stateDirectory, { recursive: true });

  const torrents = [
    {
      content_path: "/downloads/active-down",
      hash: "aaaa1111",
      name: "ActiveDown",
      state: "downloading",
    },
    {
      content_path: "/downloads/stalled-down",
      hash: "bbbb2222",
      name: "StalledDown",
      state: "stalledDL",
    },
    {
      content_path: "/downloads/manual-paused",
      hash: "cccc3333",
      name: "ManualPaused",
      state: "stoppedDL",
    },
    {
      content_path: "/downloads/seeding",
      hash: "dddd4444",
      name: "Seeding",
      state: "uploading",
    },
    {
      content_path: "",
      hash: "eeee5555",
      name: "MetadataPending",
      state: "metaDL",
      total_size: -1,
    },
  ];

  const stateOf = (hash: string): string | undefined =>
    torrents.find((entry) => entry.hash === hash)?.state;

  const postActions = new Map<string, "start" | "stop">([
    ["/api/v2/torrents/start", "start"],
    ["/api/v2/torrents/stop", "stop"],
  ]);

  const calls: { action: string; hashes: string }[] = [];
  const takeCalls = (): { action: string; hashes: string }[] => calls.splice(0);
  let isFailPost = false;

  const server = createServer((request, response) => {
    const chunks: Buffer[] = [];

    request.on("data", (chunk: Buffer) => {
      chunks.push(chunk);
    });
    request.on("end", () => {
      const url = request.url ?? "";

      if (url === "/api/v2/torrents/info" && request.method === "GET") {
        response.writeHead(200, { "content-type": "application/json" });
        response.end(JSON.stringify(torrents));

        return;
      }

      const action = postActions.get(url);

      if (action && request.method === "POST") {
        if (isFailPost) {
          response.writeHead(500);
          response.end("boom");

          return;
        }

        const body = Buffer.concat(chunks).toString("utf8");
        const hashes = new URLSearchParams(body).get("hashes") ?? "";
        const entry = torrents.find((item) => item.hash === hashes);

        calls.push({ action, hashes });

        if (entry) {
          entry.state = action === "stop" ? "stoppedDL" : "downloading";
        }

        response.writeHead(200);
        response.end("Ok.");

        return;
      }

      response.writeHead(404);
      response.end();
    });
  });

  await new Promise<void>((resolve) => {
    server.listen(0, "127.0.0.1", resolve);
  });
  testContext.after(async () => {
    await new Promise<void>((resolve) => {
      server.close(() => {
        resolve();
      });
    });
  });

  const address = server.address();

  assert.ok(address && typeof address === "object");

  const baseUrl = `http://127.0.0.1:${String(address.port)}`;
  const { bavail, bsize } = statfsSync(root);
  const available = bavail * bsize;
  const highReserve = String(available + 1_000_000);
  const midReserve = String(Math.floor(available * 0.85));
  const lowReserve = String(Math.floor(available * 0.5));
  const environment = { STATE_DIRECTORY: stateDirectory };

  const missingArguments = await runCli(
    pressureScript,
    [root, baseUrl],
    environment,
  );

  assert.equal(missingArguments.code, 2);

  const missingState = await runCli(
    pressureScript,
    [root, baseUrl, highReserve],
    { STATE_DIRECTORY: "" },
  );

  assert.equal(missingState.code, 2);

  const badLimit = await runCli(
    pressureScript,
    [root, baseUrl, "not-a-number"],
    environment,
  );

  assert.equal(badLimit.code, 2);

  const pausedFile = path.join(stateDirectory, "paused.json");

  const readPaused = (): string[] =>
    (JSON.parse(readFileSync(pausedFile, "utf8")) as string[]).toSorted(
      (a, b) => a.localeCompare(b),
    );

  isFailPost = true;

  const failedStop = await runCli(
    pressureScript,
    [root, baseUrl, highReserve],
    environment,
  );

  assert.notEqual(failedStop.code, 0);
  assert.equal(existsSync(pausedFile), false);

  isFailPost = false;

  const stopRun = await runCli(
    pressureScript,
    [root, baseUrl, highReserve],
    environment,
  );

  const stopCalls = takeCalls();

  assert.equal(stopRun.code, 0, stopRun.stderr);
  assert.deepEqual(
    stopCalls
      .filter((call) => call.action === "stop")
      .map((call) => call.hashes)
      .toSorted((a, b) => a.localeCompare(b)),
    ["aaaa1111", "bbbb2222", "eeee5555"],
  );
  assert.equal(
    stopCalls.some((call) => call.action === "start"),
    false,
  );
  assert.deepEqual(readPaused(), ["aaaa1111", "bbbb2222", "eeee5555"]);
  assert.equal(stateOf("cccc3333"), "stoppedDL");
  assert.equal(stateOf("dddd4444"), "uploading");

  const holdRun = await runCli(
    pressureScript,
    [root, baseUrl, midReserve],
    environment,
  );

  assert.equal(holdRun.code, 0, holdRun.stderr);
  assert.deepEqual(takeCalls(), []);
  assert.deepEqual(readPaused(), ["aaaa1111", "bbbb2222", "eeee5555"]);

  isFailPost = true;

  const failedResume = await runCli(
    pressureScript,
    [root, baseUrl, lowReserve],
    environment,
  );

  assert.notEqual(failedResume.code, 0);
  assert.deepEqual(takeCalls(), []);
  assert.deepEqual(readPaused(), ["aaaa1111", "bbbb2222", "eeee5555"]);
  assert.equal(stateOf("aaaa1111"), "stoppedDL");
  assert.equal(stateOf("bbbb2222"), "stoppedDL");

  isFailPost = false;

  const resumeRun = await runCli(
    pressureScript,
    [root, baseUrl, lowReserve],
    environment,
  );

  assert.equal(resumeRun.code, 0, resumeRun.stderr);
  assert.deepEqual(
    takeCalls()
      .map((call) => `${call.action}:${call.hashes}`)
      .toSorted((a, b) => a.localeCompare(b)),
    ["start:aaaa1111", "start:bbbb2222", "start:eeee5555"],
  );
  assert.deepEqual(readPaused(), []);
  assert.equal(stateOf("cccc3333"), "stoppedDL");

  // An empty path on a torrent that has metadata is still malformed.
  torrents.push({
    content_path: "",
    hash: "ffff6666",
    name: "Malformed",
    state: "uploading",
    total_size: 1024,
  });

  const malformed = await runCli(
    pressureScript,
    [root, baseUrl, highReserve],
    environment,
  );

  assert.notEqual(malformed.code, 0);
  assert.match(malformed.stderr, /incomplete torrent inventory/);
  assert.deepEqual(takeCalls(), []);
});
