import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import path from "node:path";
import { describe, it } from "node:test";

import {
  loadCredentials,
  mustKey,
  readCredential,
  readSecretFile,
  stripSingleLineEnding,
} from "./credentials.ts";
import { withWorkdir } from "./test-support.ts";

describe("credentials readers and line-ending normalization", () => {
  it("strips at most one trailing LF/CRLF while preserving spaces", () => {
    assert.equal(stripSingleLineEnding("  tok en \r\n", "/x"), "  tok en ");
    assert.equal(stripSingleLineEnding("abc\n", "/x"), "abc");
    assert.throws(() => stripSingleLineEnding("\n", "/x"), /invalid/);
    assert.throws(() => stripSingleLineEnding("a\nb\n", "/x"), /invalid/);
    assert.throws(() => stripSingleLineEnding("a\n\n", "/x"), /invalid/);
  });

  it("reads single-line secrets, key=value credentials, and credential maps", () => {
    withWorkdir("ts-lib-creds-", (directory) => {
      writeFileSync(path.join(directory, "sonarr"), "sonarr-key\r\n", "utf8");
      writeFileSync(path.join(directory, "radarr"), "radarr-key\n", "utf8");
      writeFileSync(
        path.join(directory, "samba"),
        "username=yi\r\npassword=s p a c e\r\nempty=\n",
        "utf8",
      );

      assert.equal(readCredential(directory, "sonarr"), "sonarr-key");
      assert.equal(
        readSecretFile(path.join(directory, "samba"), { keyName: "password" }),
        "s p a c e",
      );
      assert.throws(
        () =>
          readSecretFile(path.join(directory, "samba"), { keyName: "empty" }),
        /empty/,
      );
      assert.throws(
        () =>
          readSecretFile(path.join(directory, "samba"), {
            keyName: "missing",
          }),
        /missing/,
      );

      const loaded = loadCredentials(directory, ["sonarr", "radarr"]);
      assert.deepEqual(loaded, { radarr: "radarr-key", sonarr: "sonarr-key" });
      assert.equal(mustKey(loaded, "sonarr"), "sonarr-key");
      assert.throws(() => mustKey(loaded, "lidarr"), /missing credential/);
      assert.throws(
        () => readCredential(directory, "nope", { eaccesHint: " (su -)" }),
        /missing credential file/,
      );
    });
  });
});
