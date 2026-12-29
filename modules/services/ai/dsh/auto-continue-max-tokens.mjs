import { randomUUID } from "node:crypto";

export const name = "auto-continue-max-tokens";

export const continuationText =
  "Continue exactly where the previous response was cut off. " +
  "Do not restart, repeat, or summarize completed work. Finish the pending task, " +
  "using tools when needed. If a tool call was cut off, issue it again in full.";

export function apply(context) {
  const continuations = new WeakMap();

  context.on("agent/turn-stopping", async ({ agent, signal, turn }) => {
    if (signal.aborted || agent.inbox.nextStep.length > 0) return;

    const event = agent.session
      .snapshotEvents()
      .findLast(
        (candidate) =>
          candidate.type === "assistant/message" &&
          candidate.data.turn === turn,
      );

    if (
      event?.data.message.source.replayState?.response?.stopReason !== "length"
    ) {
      return;
    }

    const previous = continuations.get(agent);
    const count = previous?.turn === turn ? previous.count : 0;
    if (count >= 2) return;

    continuations.set(agent, { count: count + 1, turn });

    const [compacted] = await Promise.allSettled([
      (async () =>
        await agent.ctx
          .get("compaction")
          ?.compactIfNeeded(agent, "context-overflow", signal))(),
    ]);

    if (compacted.status === "rejected") {
      context.logger.warn(
        "forced compaction before output-limit continuation failed: %s",
        compacted.reason instanceof Error
          ? compacted.reason.message
          : String(compacted.reason),
      );
    }

    if (signal.aborted) return;

    const content = Object.freeze([
      Object.freeze({
        text: continuationText,
        type: "text",
      }),
    ]);

    const source = Object.freeze({ kind: "max-token-continuation" });
    agent.steer(
      Object.freeze({
        content,
        id: randomUUID(),
        role: "user",
        source,
      }),
    );
  });
}
