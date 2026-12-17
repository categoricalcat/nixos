// Live build log WebSocket client for Hydra's hydra-ws daemon.

import { assertWsUrl, isRecord } from "./hydra.ts";

export interface LiveLogOptions {
  buildId: number;
  onLogLine: (line: string) => void;
  onStreamStart?: () => void;
  wsUrl: string;
}

export interface LiveLogSession {
  close: () => void;
  hasReceivedOutput: () => boolean;
  isStreaming: () => boolean;
  requestStart: () => void;
  waitForDrain: (maxMs?: number) => Promise<void>;
}

const PING_INTERVAL_MS = 25_000;

export const openLiveLog = (options: LiveLogOptions): LiveLogSession => {
  assertWsUrl(options.wsUrl);
  let socket: null | WebSocket = null;
  let pingTimer: null | ReturnType<typeof setInterval> = null;
  let isClosed = false;
  let isEnded = false;
  let isStreamingNow = false;
  let hasStartedCallbackFired = false;
  let hasOutput = false;
  const drainWaiters: (() => void)[] = [];

  const resolveDrain = (): void => {
    while (drainWaiters.length > 0) {
      drainWaiters.pop()?.();
    }
  };

  const stopPing = (): void => {
    if (pingTimer === null) return;
    clearInterval(pingTimer);
    pingTimer = null;
  };

  const sendJson = (payload: Record<string, unknown>): void => {
    if (socket?.readyState !== WebSocket.OPEN) return;

    try {
      socket.send(JSON.stringify(payload));
    } catch {
      // Fall back silently; HTTP polling remains authoritative.
    }
  };

  const handleMessage = (raw: string): void => {
    let parsed: unknown;

    try {
      parsed = JSON.parse(raw);
    } catch {
      return;
    }

    if (!isRecord(parsed)) return;

    const messageType = parsed["type"];

    if (messageType === "buildFinished" || messageType === "logsEnd") {
      isEnded = true;
      isStreamingNow = false;
      resolveDrain();
      return;
    }

    if (messageType === "logLine" && typeof parsed["line"] === "string") {
      hasOutput = true;
      options.onLogLine(parsed["line"]);
      return;
    }

    if (!(messageType === "logsStart" && parsed["success"] === true)) {
      return;
    }

    isStreamingNow = true;

    if (hasStartedCallbackFired) {
      return;
    }

    hasStartedCallbackFired = true;
    options.onStreamStart?.();
  };

  const connect = (): void => {
    if (isClosed || isEnded) return;

    if (
      socket !== null &&
      (socket.readyState === WebSocket.CONNECTING ||
        socket.readyState === WebSocket.OPEN)
    ) {
      return;
    }

    try {
      const ws = new WebSocket(options.wsUrl);
      socket = ws;

      ws.addEventListener("open", () => {
        if (isClosed) {
          ws.close();
          return;
        }

        stopPing();
        pingTimer = setInterval(() => {
          sendJson({ type: "ping" });
        }, PING_INTERVAL_MS);
        pingTimer.unref();
        sendJson({ buildId: options.buildId, type: "logsStart" });
      });

      ws.addEventListener("message", (event) => {
        if (typeof event.data === "string") handleMessage(event.data);
      });

      ws.addEventListener("error", () => {
        isStreamingNow = false;
      });

      ws.addEventListener("close", () => {
        stopPing();
        isStreamingNow = false;
        if (socket === ws) socket = null;
        if (isEnded || isClosed) resolveDrain();
      });
    } catch {
      socket = null;
    }
  };

  connect();

  return {
    close: () => {
      isClosed = true;
      stopPing();

      if (socket !== null) {
        try {
          socket.close();
        } catch {
          // Ignore close errors during teardown.
        }

        socket = null;
      }

      resolveDrain();
    },
    hasReceivedOutput: () => hasOutput,
    isStreaming: () => isStreamingNow,
    requestStart: () => {
      if (isClosed || isEnded || isStreamingNow) return;

      if (socket === null) {
        connect();
        return;
      }

      if (socket.readyState === WebSocket.OPEN) {
        sendJson({ buildId: options.buildId, type: "logsStart" });
      }
    },
    waitForDrain: async (maxMs = 500) => {
      if (!isStreamingNow || isEnded || isClosed) return;

      await new Promise<void>((resolve) => {
        const timer = setTimeout(() => {
          resolve();
        }, maxMs);
        timer.unref();
        drainWaiters.push(() => {
          clearTimeout(timer);
          resolve();
        });
      });
    },
  };
};
