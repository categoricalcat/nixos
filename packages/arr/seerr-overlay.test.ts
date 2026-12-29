// Smoke and fail-closed guard tests for seerr-overlay.ts, ported from
// seerr-settings-overlay-test.sh: the overlay runs as a subprocess exactly
// like the systemd preStart invokes the wrapper.

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import {
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { test } from "node:test";

import { withSyncCleanup } from "../ts-lib/outcome.ts";
import { seerrTestTargets } from "./test-support.ts";

const overlayScript = path.join(import.meta.dirname, "seerr-overlay.ts");

const statMode = (file: string): number => statSync(file).mode & 0o777;

const run = (...arguments_: string[]) =>
  spawnSync(process.execPath, [overlayScript, ...arguments_], {
    encoding: "utf8",
  });

const workdir = () => {
  const work = mkdtempSync(path.join(tmpdir(), "seerr-overlay-test-"));
  const badCreds = path.join(work, "bad-creds");
  const creds = path.join(work, "creds");
  const settings = path.join(work, "settings.json");
  const targets = path.join(work, "targets.json");
  mkdirSync(badCreds);
  mkdirSync(creds);
  writeFileSync(targets, JSON.stringify(seerrTestTargets));
  writeFileSync(path.join(creds, "radarr"), "radarr-key\n");
  writeFileSync(path.join(creds, "sonarr"), "sonarr-key");
  writeFileSync(path.join(badCreds, "sonarr"), "sonarr-key");
  return { badCreds, creds, settings, targets, work };
};

const withWorkdir =
  (body: (context: ReturnType<typeof workdir>) => void): (() => void) =>
  () => {
    const context = workdir();

    withSyncCleanup(
      () => {
        body(context);
      },
      () => {
        rmSync(context.work, { force: true, recursive: true });
      },
    );
  };

test(
  "usage and missing-target behavior",
  withWorkdir(({ creds, settings, targets }) => {
    assert.equal(run().status, 2);
    // Missing target is a no-op: the setup wizard has not run yet.
    assert.equal(run(settings, targets, creds).status, 0);
    assert.equal(existsSync(settings), false);
  }),
);

test(
  "broken symlinks, non-ENOENT stat errors, invalid JSON, and bad creds fail closed",
  withWorkdir(({ badCreds, creds, settings, targets, work }) => {
    symlinkSync(path.join(work, "missing.json"), settings);
    assert.equal(run(settings, targets, creds).status, 1);
    assert.equal(lstatSync(settings).isSymbolicLink(), true);
    assert.equal(existsSync(settings), false);
    rmSync(settings);

    // Self-referential symlink (ELOOP) must fail closed, never exit 0.
    symlinkSync(settings, settings);
    assert.equal(run(settings, targets, creds).status, 1);
    rmSync(settings);

    // Non-directory parent (ENOTDIR) must fail closed, never masquerade as ENOENT.
    const regularParent = path.join(work, "regular-file");
    writeFileSync(regularParent, "x");
    assert.equal(
      run(path.join(regularParent, "settings.json"), targets, creds).status,
      1,
    );

    // Directory target must fail closed.
    mkdirSync(settings);
    assert.equal(run(settings, targets, creds).status, 1);
    rmSync(settings, { recursive: true });

    for (const bad of ["{broken", "", "[]", "{}{}"]) {
      writeFileSync(settings, bad);
      assert.equal(run(settings, targets, creds).status, 1);
      assert.equal(readFileSync(settings, "utf8"), bad);
    }

    const sentinel = '{"radarr":[{"id":0,"apiKey":"keep"}]}\n';
    writeFileSync(settings, sentinel);

    // Malformed targets.json leaves settings.json untouched.
    const badTargets = path.join(work, "bad-targets.json");

    for (const badTargetJson of [
      "[]",
      "{}",
      '{"radarr":{},"sonarr":{},"jellyfin":"bad"}',
    ]) {
      writeFileSync(badTargets, badTargetJson);
      assert.equal(run(settings, badTargets, creds).status, 1);
      assert.equal(readFileSync(settings, "utf8"), sentinel);
    }

    // Missing radarr credential.
    assert.equal(run(settings, targets, badCreds).status, 1);
    assert.equal(readFileSync(settings, "utf8"), sentinel);

    for (const badValue of ["", "\n", "k1\nk2\n"]) {
      writeFileSync(path.join(badCreds, "radarr"), badValue);
      assert.equal(run(settings, targets, badCreds).status, 1);
      assert.equal(readFileSync(settings, "utf8"), sentinel);
    }
  }),
);

test(
  "overlay pins servers, preserves unrelated fields, and is idempotent",
  withWorkdir(({ creds, settings, targets }) => {
    const richSettings = {
      jellyfin: {
        apiKey: "jf-key",
        externalHostname: "https://jellyfin.aset.love",
        ip: "jellyfin.aset.love",
        port: 443,
        urlBase: "/jf",
        useSsl: true,
      },
      main: { apiKey: "seerr-own-key" },
      notifications: { email: { enabled: false } },
      radarr: [
        {
          activeProfileId: 7,
          apiKey: "stale",
          baseUrl: "/r",
          hostname: "radarr.aset.love",
          id: 0,
          port: 443,
          useSsl: true,
        },
        {
          apiKey: "stale",
          baseUrl: "",
          hostname: "radarr.aset.love",
          id: 1,
          is4k: true,
          port: 443,
          useSsl: true,
        },
      ],
      sonarr: [
        {
          apiKey: "stale",
          baseUrl: "/s",
          hostname: "sonarr.aset.love",
          id: 0,
          port: 443,
          useSsl: true,
        },
      ],
    };

    writeFileSync(settings, `${JSON.stringify(richSettings, null, 2)}\n`);
    assert.equal(run(settings, targets, creds).status, 0);
    assert.equal(statMode(settings), 0o600);
    const once = JSON.parse(readFileSync(settings, "utf8"));
    assert.deepEqual(once.main, { apiKey: "seerr-own-key" });
    assert.deepEqual(once.notifications, { email: { enabled: false } });
    assert.deepEqual(once.jellyfin, {
      ...richSettings.jellyfin,
      ...seerrTestTargets.jellyfin,
    });
    assert.deepEqual(once.radarr[0], {
      ...richSettings.radarr[0],
      ...seerrTestTargets.radarr,
      apiKey: "radarr-key",
    });
    assert.deepEqual(once.radarr[1], {
      ...richSettings.radarr[1],
      ...seerrTestTargets.radarr,
      apiKey: "radarr-key",
    });
    assert.deepEqual(once.sonarr[0], {
      ...richSettings.sonarr[0],
      ...seerrTestTargets.sonarr,
      apiKey: "sonarr-key",
    });

    const firstPass = readFileSync(settings, "utf8");
    assert.equal(run(settings, targets, creds).status, 0);
    assert.equal(readFileSync(settings, "utf8"), firstPass);
  }),
);

test(
  "absent jellyfin stays absent; omitted jellyfin target stays untouched",
  withWorkdir(({ creds, settings, targets, work }) => {
    writeFileSync(
      settings,
      '{"radarr":[{"id":0,"hostname":"radarr.aset.love"}]}\n',
    );
    assert.equal(run(settings, targets, creds).status, 0);
    const result = JSON.parse(readFileSync(settings, "utf8"));
    assert.equal(Object.hasOwn(result, "jellyfin"), false);
    assert.deepEqual(result.radarr[0], {
      hostname: "radarr.aset.love",
      id: 0,
      ...seerrTestTargets.radarr,
      apiKey: "radarr-key",
    });

    const noJellyfinTargets = { ...seerrTestTargets };
    delete noJellyfinTargets.jellyfin;
    const noJellyfinTargetsFile = path.join(work, "no-jf-targets.json");
    writeFileSync(noJellyfinTargetsFile, JSON.stringify(noJellyfinTargets));
    writeFileSync(
      settings,
      '{"jellyfin":{"ip":"jellyfin.aset.love","port":443},"radarr":[{"id":0,"hostname":"radarr.aset.love"}]}\n',
    );
    assert.equal(run(settings, noJellyfinTargetsFile, creds).status, 0);
    const untouched = JSON.parse(readFileSync(settings, "utf8"));
    assert.deepEqual(untouched.jellyfin, {
      ip: "jellyfin.aset.love",
      port: 443,
    });
  }),
);
