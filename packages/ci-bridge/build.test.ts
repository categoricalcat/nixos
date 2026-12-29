import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import net from "node:net";
import { tmpdir } from "node:os";
import path from "node:path";
import { test } from "node:test";
import { setTimeout as delay } from "node:timers/promises";

import { withCleanup, withSyncCleanup } from "../ts-lib/outcome.ts";
import {
  extractFailedDerivations,
  isAnyRemoteBuilderOnline,
  isRemoteTransportFailure,
  isSshBannerReachable,
  parseProbeTargets,
  resolveBuildSpec,
} from "./build.ts";
import {
  loadManifest,
  type RunManifest,
  safeJobToken,
  withSlotLock,
} from "./common.ts";

const listenLoopback = (server: net.Server): Promise<void> =>
  new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => {
      resolve();
    });
  });

const closeServer = (server: net.Server): Promise<void> =>
  new Promise((resolve) => {
    server.close(() => {
      resolve();
    });
  });

test("parseProbeTargets parses host, IPv6, and rejects malformed ports", () => {
  assert.deepEqual(parseProbeTargets(undefined), []);
  assert.deepEqual(parseProbeTargets(""), []);
  assert.deepEqual(parseProbeTargets("builder.internal:24212, [::1]:2222"), [
    { host: "builder.internal", port: 24_212 },
    { host: "::1", port: 2222 },
  ]);
  assert.throws(
    () => parseProbeTargets("builder.internal"),
    /invalid probe target/,
  );
  assert.throws(
    () => parseProbeTargets("builder.internal:99999"),
    /invalid probe target/,
  );
});

test("isRemoteTransportFailure distinguishes SSH drops from derivation build failures", () => {
  assert.equal(
    isRemoteTransportFailure(
      "warning: cannot connect to host 'yitaishi': Connection timed out",
    ),
    true,
  );
  assert.equal(
    isRemoteTransportFailure(
      "error: unexpected end-of-file reading from ssh-ng://nix-builder@yitaishi",
    ),
    true,
  );
  assert.equal(
    isRemoteTransportFailure(
      "error: builder for '/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-foo.drv' failed with exit code 1",
    ),
    false,
  );
  assert.equal(
    isRemoteTransportFailure(
      "error: Cannot build '/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-foo.drv'.\nReason: builder failed with exit code 1.\nConnection timed out in test",
    ),
    false,
  );
});

test("extractFailedDerivations prioritizes nix log hints and falls back cleanly", () => {
  const dependency =
    "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-shared-dep.drv";

  const top = "/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-top.drv";

  const stderr = `
error: Cannot build '${top}'.
error: builder for '${dependency}' failed with exit code 1
For full logs, run:
  nix log ${dependency}
`;

  assert.deepEqual(extractFailedDerivations(stderr, top), [dependency, top]);
  assert.deepEqual(extractFailedDerivations("unrecognized error", top), [top]);
});

test("isSshBannerReachable detects real SSH banners, rejects non-SSH servers, and caches probe results", async () => {
  const root = mkdtempSync(path.join(tmpdir(), "ci-bridge-probe-"));

  const sshServer = net.createServer((socket) => {
    socket.write("SSH-2.0-OpenSSH_9.9\r\n");
    socket.end();
  });

  const httpServer = net.createServer((socket) => {
    socket.write("HTTP/1.1 200 OK\r\n\r\n");
    socket.end();
  });

  await withCleanup(
    async () => {
      await listenLoopback(sshServer);
      await listenLoopback(httpServer);

      const sshAddress = sshServer.address() as net.AddressInfo;
      const httpAddress = httpServer.address() as net.AddressInfo;

      assert.equal(
        await isSshBannerReachable(
          { host: "127.0.0.1", port: sshAddress.port },
          1000,
        ),
        true,
      );
      assert.equal(
        await isSshBannerReachable(
          { host: "127.0.0.1", port: httpAddress.port },
          1000,
        ),
        false,
      );

      const targets = [{ host: "127.0.0.1", port: sshAddress.port }];
      assert.equal(
        await isAnyRemoteBuilderOnline(targets, root, 1000, 60_000, false),
        true,
      );

      // Stop server; cached result stays true within TTL, forceRefresh detects offline.
      await closeServer(sshServer);
      assert.equal(
        await isAnyRemoteBuilderOnline(targets, root, 500, 60_000, false),
        true,
      );
      assert.equal(
        await isAnyRemoteBuilderOnline(targets, root, 500, 60_000, true),
        false,
      );
    },
    () => {
      sshServer.close();
      httpServer.close();
      rmSync(root, { force: true, recursive: true });
    },
  );
});

test("withSlotLock caps concurrent local builds to slotCount", async () => {
  const root = mkdtempSync(path.join(tmpdir(), "ci-bridge-slots-"));

  await withCleanup(
    async () => {
      let active = 0;
      let peak = 0;
      const slotsSeen = new Set<number>();

      const runTask = async (slotIndex: number): Promise<void> => {
        slotsSeen.add(slotIndex);
        active += 1;
        peak = Math.max(peak, active);
        await delay(80);
        active -= 1;
      };

      const tasks: Promise<void>[] = [];

      for (let index = 0; index < 6; index += 1) {
        tasks.push(withSlotLock(root, 2, runTask, 25));
      }

      await Promise.all(tasks);

      assert.equal(peak, 2);
      assert.deepEqual(slotsSeen, new Set([0, 1]));
    },
    () => {
      rmSync(root, { force: true, recursive: true });
    },
  );
});

test("safeJobToken avoids path traversal and preserves distinctness", () => {
  const first = safeJobToken("../nixos-a");
  const second = safeJobToken(".._nixos-a");
  assert.ok(!first.includes("/"));
  assert.ok(!first.includes(".."));
  assert.notEqual(first, second);
});

test("resolveBuildSpec reads drvPath from manifest when omitted and rejects mismatches", () => {
  const drvPath = "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-demo.drv";

  const manifest: RunManifest = {
    branch: "develop",
    evaluatedAt: "2026-12-26T00:00:00.000Z",
    event: "push",
    jobs: {
      demo: {
        cached: false,
        drvPath,
        outputs: { out: "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-demo" },
      },
    },
    repository: "yi/nixos",
    revision: "1".repeat(40),
    runKey: "run-1",
    version: 1,
  };

  assert.equal(resolveBuildSpec(manifest, "run-1", "demo").drvPath, drvPath);
  assert.equal(
    resolveBuildSpec(manifest, "run-1", "demo", drvPath).drvPath,
    drvPath,
  );
  assert.throws(
    () =>
      resolveBuildSpec(
        manifest,
        "run-1",
        "demo",
        "/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-other.drv",
      ),
    /drvPath mismatch/,
  );
  assert.throws(
    () => resolveBuildSpec(manifest, "run-1", "missing"),
    /not found in manifest/,
  );
});

test("loadManifest accepts valid manifests with optional after and rejects malformed entries", () => {
  const root = mkdtempSync(path.join(tmpdir(), "ci-bridge-manifest-"));

  withSyncCleanup(
    () => {
      const validPath = path.join(root, "valid.json");

      const validManifest: RunManifest = {
        branch: "develop",
        evaluatedAt: "2026-12-27T00:00:00.000Z",
        event: "push",
        jobs: {
          "deploy-yifuwuqi": {
            cached: false,
            drvPath: "/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-deploy.drv",
            outputs: {
              out: "/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-deploy",
            },
          },
          "nixos-yifuwuqi": {
            after: "deploy-yifuwuqi",
            cached: false,
            drvPath: "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixos.drv",
            outputs: {
              out: "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixos",
            },
          },
        },
        repository: "yi/nixos",
        revision: "1".repeat(40),
        runKey: "run-1",
        version: 1,
      };

      writeFileSync(validPath, JSON.stringify(validManifest));
      assert.deepEqual(loadManifest(validPath), validManifest);

      const invalidCases = [
        { ...validManifest, evaluatedAt: 123 },
        {
          ...validManifest,
          jobs: {
            "nixos-yifuwuqi": {
              after: "",
              cached: false,
              drvPath: "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixos.drv",
              outputs: {
                out: "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-nixos",
              },
            },
          },
        },
        {
          ...validManifest,
          jobs: {
            demo: {
              cached: "no",
              drvPath: "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-demo.drv",
              outputs: {
                out: "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-demo",
              },
            },
          },
        },
        {
          ...validManifest,
          jobs: {
            demo: {
              cached: false,
              drvPath: "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-demo.drv",
              outputs: { out: 42 },
            },
          },
        },
      ];

      for (const [index, payload] of invalidCases.entries()) {
        const badPath = path.join(root, `bad-${index}.json`);
        writeFileSync(badPath, JSON.stringify(payload));
        assert.throws(() => loadManifest(badPath), /invalid run manifest/);
      }
    },
    () => {
      rmSync(root, { force: true, recursive: true });
    },
  );
});
