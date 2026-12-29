import assert from "node:assert/strict";
import test from "node:test";

import { apply, continuationText } from "./auto-continue-max-tokens.mjs";

const assistantEvent = (turn, stopReason) => ({
  data: {
    message: {
      source: {
        replayState: {
          response: { stopReason },
        },
      },
    },
    turn,
  },
  type: "assistant/message",
});

test("forces compaction and bounds automatic output-limit continuations", async () => {
  const listeners = new Map();
  const warnings = [];
  const compactions = [];
  const steered = [];
  const events = [assistantEvent(4, "length")];

  const compaction = {
    async compactIfNeeded(agent, trigger, signal) {
      compactions.push({ agent, signal, trigger });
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
    steer: (message) => {
      steered.push(message);
    },
  };

  const signal = { aborted: false };

  const context = {
    logger: {
      warn: (...arguments_) => {
        warnings.push(arguments_);
      },
    },
    on: (event, listener) => listeners.set(event, listener),
  };

  apply(context);
  const stop = listeners.get("agent/turn-stopping");
  assert.equal(typeof stop, "function");

  await stop({ agent, signal, turn: 4 });
  await stop({ agent, signal, turn: 4 });
  await stop({ agent, signal, turn: 4 });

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
  await stop({ agent, signal, turn: 5 });
  assert.equal(steered.length, 2);
});

test("continues when forced compaction fails", async () => {
  let isWarned = false;
  let isSteered = false;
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
      isSteered = true;
    },
  };

  apply({
    logger: {
      warn: (_format, message) => {
        isWarned = message === "summary failed";
      },
    },
    on: (_event, listener) => {
      stop = listener;
    },
  });

  await stop({ agent, signal: { aborted: false }, turn: 1 });
  assert.equal(isWarned, true);
  assert.equal(isSteered, true);
});
