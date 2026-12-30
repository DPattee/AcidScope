import http from "node:http";
import type { AddressInfo } from "node:net";
import { WebSocketServer } from "ws";
import { afterEach, describe, expect, it } from "vitest";
import type { WebSocketEvent } from "../src/api/types.js";
import { AcidScopeWebSocketClient, type WSConnectionStatus } from "../src/api/ws-client.js";
import { makeSnapshot } from "./fixtures.js";

function waitFor(condition: () => boolean, timeoutMs = 3000): Promise<void> {
  return new Promise((resolve, reject) => {
    const start = Date.now();
    const timer = setInterval(() => {
      if (condition()) {
        clearInterval(timer);
        resolve();
      } else if (Date.now() - start > timeoutMs) {
        clearInterval(timer);
        reject(new Error("Timed out waiting for condition"));
      }
    }, 15);
  });
}

describe("AcidScopeWebSocketClient", () => {
  const cleanups: Array<() => Promise<void> | void> = [];

  afterEach(async () => {
    for (const fn of cleanups.splice(0).reverse()) {
      await fn();
    }
  });

  async function startMockWSServer(expectedToken: string) {
    const server = http.createServer();
    const wss = new WebSocketServer({ noServer: true });
    let upgradeAttempts = 0;
    const receivedCommands: unknown[] = [];

    server.on("upgrade", (req, socket, head) => {
      upgradeAttempts += 1;
      if (req.url !== "/api/v1/ws" || req.headers.authorization !== `Bearer ${expectedToken}`) {
        socket.write("HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n");
        socket.destroy();
        return;
      }
      wss.handleUpgrade(req, socket, head, (ws) => {
        wss.emit("connection", ws, req);
      });
    });

    wss.on("connection", (ws) => {
      ws.send(JSON.stringify({ type: "state.snapshot", payload: makeSnapshot() }));
      ws.on("message", (data) => {
        const cmd = JSON.parse(data.toString("utf8")) as { type: string; ts?: number };
        receivedCommands.push(cmd);
        if (cmd.type === "ping" && typeof cmd.ts === "number") {
          ws.send(JSON.stringify({ type: "pong", ts: cmd.ts }));
        }
      });
    });

    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", () => resolve()));
    const { port } = server.address() as AddressInfo;

    cleanups.push(async () => {
      for (const ws of wss.clients) ws.terminate();
      await new Promise<void>((resolve) => wss.close(() => resolve()));
      await new Promise<void>((resolve) => server.close(() => resolve()));
    });

    return {
      hostUrl: `http://127.0.0.1:${port}`,
      wss,
      receivedCommands,
      getUpgradeAttempts: () => upgradeAttempts,
    };
  }

  it("authenticates with Bearer header, subscribes, handles ping/pong, and receives events", async () => {
    const mock = await startMockWSServer("ws-secret");
    const statuses: WSConnectionStatus[] = [];
    const events: WebSocketEvent[] = [];

    const client = new AcidScopeWebSocketClient({
      hostUrl: mock.hostUrl,
      token: "ws-secret",
      channels: ["state", "metrics"],
      pingIntervalMs: 80,
      pongTimeoutMs: 500,
      initialReconnectDelayMs: 30,
      maxReconnectDelayMs: 100,
      jitterRatio: 0,
      onStatusChange: (status) => statuses.push(status),
      onEvent: (event) => events.push(event),
    });
    cleanups.push(() => client.disconnect());

    client.connect();

    await waitFor(
      () =>
        statuses.includes("connected") &&
        events.some((e) => e.type === "state.snapshot") &&
        events.some((e) => e.type === "pong"),
    );

    expect(mock.receivedCommands[0]).toEqual({
      type: "subscribe",
      channels: ["state", "metrics"],
    });

    for (const ws of mock.wss.clients) {
      ws.send(
        JSON.stringify({
          type: "metrics.updated",
          payload: { renderFps: 60, gpuFrameMs: 3.5, ndiReceiverCount: 3, droppedFrames: 0 },
        }),
      );
    }

    await waitFor(() => events.some((e) => e.type === "metrics.updated" && e.payload.ndiReceiverCount === 3));
  });

  it("halts reconnect loop on HTTP 401 unauthorized response", async () => {
    const mock = await startMockWSServer("real-token");
    const statuses: WSConnectionStatus[] = [];

    const client = new AcidScopeWebSocketClient({
      hostUrl: mock.hostUrl,
      token: "wrong-token",
      initialReconnectDelayMs: 25,
      maxReconnectDelayMs: 50,
      jitterRatio: 0,
      onStatusChange: (status) => statuses.push(status),
    });
    cleanups.push(() => client.disconnect());

    client.connect();
    await waitFor(() => statuses.includes("unauthorized"));
    await new Promise((r) => setTimeout(r, 150));

    expect(mock.getUpgradeAttempts()).toBe(1);
    expect(client.status).toBe("unauthorized");
  });

  it("reconnects automatically after unexpected disconnect", async () => {
    const mock = await startMockWSServer("ws-secret");
    let connectedCount = 0;

    const client = new AcidScopeWebSocketClient({
      hostUrl: mock.hostUrl,
      token: "ws-secret",
      pingIntervalMs: 0,
      initialReconnectDelayMs: 30,
      maxReconnectDelayMs: 80,
      jitterRatio: 0,
      onStatusChange: (status) => {
        if (status === "connected") connectedCount += 1;
      },
    });
    cleanups.push(() => client.disconnect());

    client.connect();
    await waitFor(() => connectedCount === 1);

    for (const ws of mock.wss.clients) {
      ws.close(1011, "Server bounce");
    }

    await waitFor(() => connectedCount >= 2);
    expect(mock.getUpgradeAttempts()).toBeGreaterThanOrEqual(2);
  });

  it("does not throw unhandled error when disconnecting or updating config while CONNECTING", async () => {
    const server = http.createServer();
    const wss = new WebSocketServer({ noServer: true });
    // Intentionally stall upgrade handshake so client stays CONNECTING.
    server.on("upgrade", () => {});
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", () => resolve()));
    const { port } = server.address() as AddressInfo;
    cleanups.push(async () => {
      await new Promise<void>((resolve) => wss.close(() => resolve()));
      server.closeAllConnections?.();
      await new Promise<void>((resolve) => server.close(() => resolve()));
    });

    const uncaught: unknown[] = [];
    const onUncaught = (err: unknown) => uncaught.push(err);
    process.on("uncaughtException", onUncaught);
    cleanups.push(() => {
      process.off("uncaughtException", onUncaught);
    });

    const client = new AcidScopeWebSocketClient({
      hostUrl: `http://127.0.0.1:${port}`,
      token: "t1",
      pingIntervalMs: 0,
      initialReconnectDelayMs: 50,
      maxReconnectDelayMs: 100,
      jitterRatio: 0,
    });
    cleanups.push(() => client.disconnect());

    client.connect();
    expect(client.status).toBe("connecting");
    client.updateConfig(`http://127.0.0.1:${port}`, "t2");
    client.disconnect();
    await new Promise((r) => setTimeout(r, 80));

    expect(uncaught).toHaveLength(0);
    expect(client.status).toBe("disconnected");
  });

  it("cleanly terminates socket on unexpected-response (401/500) without unhandled error", async () => {
    const server = http.createServer();
    let responseStatus = 401;
    server.on("upgrade", (_req, socket) => {
      socket.write(`HTTP/1.1 ${responseStatus} Error\r\nConnection: close\r\n\r\n`);
      socket.end();
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", () => resolve()));
    const { port } = server.address() as AddressInfo;
    cleanups.push(async () => {
      server.closeAllConnections?.();
      await new Promise<void>((resolve) => server.close(() => resolve()));
    });

    const uncaught: unknown[] = [];
    const onUncaught = (err: unknown) => uncaught.push(err);
    process.on("uncaughtException", onUncaught);
    cleanups.push(() => {
      process.off("uncaughtException", onUncaught);
    });

    const statuses: WSConnectionStatus[] = [];
    const client = new AcidScopeWebSocketClient({
      hostUrl: `http://127.0.0.1:${port}`,
      token: "bad",
      pingIntervalMs: 0,
      initialReconnectDelayMs: 25,
      maxReconnectDelayMs: 50,
      jitterRatio: 0,
      onStatusChange: (status) => statuses.push(status),
    });
    cleanups.push(() => client.disconnect());

    client.connect();
    await waitFor(() => statuses.includes("unauthorized"));
    responseStatus = 500;
    client.reconnect();
    await waitFor(() => statuses.includes("error"));
    client.disconnect();
    await new Promise((r) => setTimeout(r, 80));

    expect(uncaught).toHaveLength(0);
  });
});
