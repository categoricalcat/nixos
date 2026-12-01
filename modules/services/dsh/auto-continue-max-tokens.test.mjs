import assert from "node:assert/strict";
import test from "node:test";

import {
  apply,
  continuationText,
} from "./auto-continue-max-tokens.mjs";

const assistantEvent = (turn, stopReason) => ({
  type: "assistant/message",
  data: {
    turn,
    message: {
      source: {
        replayState: {
          response: { stopReason },
        },
      },
    },
  },
});

test("forces compaction and bounds automatic output-limit continuations", async () => {
  const listeners = new Map();
  const warnings = [];
  const compactions = [];
  const steered = [];
  const events = [assistantEvent(4, "length")];
  const compaction = {
    async compactIfNeeded(agent, trigger, signal) {
      compactions.push({ agent, trigger, signal });
    },
  };
  const agent = {
    ctx: {
      get(service) {
        assert.equal(service, "compaction");
        return compaction;
      },
    },
    inbox: { nextStep: [] },
    session: { snapshotEvents: () => events },
    steer: (message) => steered.push(message),
  };
  const signal = { aborted: false };
  const ctx = {
    logger: { warn: (...arguments_) => warnings.push(arguments_) },
    on: (event, listener) => listeners.set(event, listener),
  };

  apply(ctx);
  const stop = listeners.get("agent/turn-stopping");
  assert.equal(typeof stop, "function");

  await stop({ agent, turn: 4, signal });
  await stop({ agent, turn: 4, signal });
  await stop({ agent, turn: 4, signal });

  assert.equal(compactions.length, 2);
  assert.deepEqual(
    compactions.map(({ trigger }) => trigger),
    ["context-overflow", "context-overflow"],
  );
  assert.equal(steered.length, 2);
  assert.equal(steered[0].role, "user");
  assert.equal(steered[0].source.kind, "max-token-continuation");
  assert.equal(steered[0].content[0].text, continuationText);
  assert.equal(warnings.length, 0);

  events.push(assistantEvent(5, "stop"));
  await stop({ agent, turn: 5, signal });
  assert.equal(steered.length, 2);
});

test("continues when forced compaction fails", async () => {
  let warned = false;
  let steered = false;
  let stop;
  const agent = {
    ctx: {
      get: () => ({
        compactIfNeeded: async () => {
          throw new Error("summary failed");
        },
      }),
    },
    inbox: { nextStep: [] },
    session: { snapshotEvents: () => [assistantEvent(1, "length")] },
    steer: () => {
      steered = true;
    },
  };

  apply({
    logger: {
      warn: (_format, message) => {
        warned = message === "summary failed";
      },
    },
    on: (_event, listener) => {
      stop = listener;
    },
  });

  await stop({ agent, turn: 1, signal: { aborted: false } });
  assert.equal(warned, true);
  assert.equal(steered, true);
});
