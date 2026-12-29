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
  rmSync,
  writeFileSync,
} from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { promisify } from "node:util";

import { fromPromise, Result } from "../ts-lib/outcome.ts";
import { parseMediaCliConfig } from "./media-io.ts";

const execFileAsync = promisify(execFile);
const auditScript = path.join(import.meta.dirname, "media-audit.ts");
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
): Promise<{ code: number; stderr: string; stdout: string }> => {
  const outcome = await fromPromise(
    execFileAsync(process.execPath, [script, ...arguments_]),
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
      category: "radarr",
      content_path: path.join(completeDirectory, "MovieOne"),
      hash: "aaaa1111bbbb2222",
      name: "MovieOne",
      ratio: 3.1,
      size: 16_384,
      state: "stalledUP",
    },
    {
      category: "tv-sonarr",
      content_path: path.join(completeDirectory, "SharedPack"),
      hash: "cccc3333dddd4444",
      name: "SharedPack",
      ratio: 1.5,
      size: 16_384,
      state: "stalledUP",
    },
    {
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
