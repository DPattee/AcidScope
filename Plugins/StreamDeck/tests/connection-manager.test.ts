import http from "node:http";
import type { AddressInfo } from "node:net";
import { WebSocketServer } from "ws";
import { afterEach, describe, expect, it } from "vitest";
import { ConnectionManager, type StateChangeReason } from "../src/api/connection-manager.js";
import type { GlobalSettings } from "../src/settings.js";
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

describe("ConnectionManager", () => {
  const cleanups: Array<() => Promise<void> | void> = [];

  afterEach(async () => {
    for (const fn of cleanups.splice(0).reverse()) {
      await fn();
    }
  });

  async function startMockServer(options: { localToken: string; pairedToken: string; pin: string }) {
    const server = http.createServer((req, res) => {
      const chunks: Buffer[] = [];
      req.on("data", (c: Buffer) => chunks.push(c));
      req.on("end", () => {
        if (req.method === "GET" && req.url === "/api/v1/state") {
          if (req.headers.authorization === `Bearer ${options.localToken}` || req.headers.authorization === `Bearer ${options.pairedToken}`) {
            res.writeHead(200, { "Content-Type": "application/json" });
            res.end(JSON.stringify(makeSnapshot()));
            return;
          }
          res.writeHead(401, { "Content-Type": "application/json" });
          res.end(JSON.stringify({ error: "Unauthorized" }));
          return;
        }
        if (req.method === "POST" && req.url === "/api/v1/auth/pair") {
          const body = JSON.parse(Buffer.concat(chunks).toString("utf8")) as { pin: string };
          if (body.pin === options.pin) {
            res.writeHead(201, { "Content-Type": "application/json" });
            res.end(
              JSON.stringify({
                clientId: "sd-client-1",
                token: options.pairedToken,
                serverId: "server-123",
                serverName: "Studio Mac — AcidScope",
              }),
            );
            return;
          }
          res.writeHead(401, { "Content-Type": "application/json" });
          res.end(JSON.stringify({ error: "Invalid PIN" }));
          return;
        }
        res.writeHead(404);
        res.end();
      });
    });

    const wss = new WebSocketServer({ noServer: true });
    server.on("upgrade", (req, socket, head) => {
      const auth = req.headers.authorization;
      if (auth === `Bearer ${options.localToken}` || auth === `Bearer ${options.pairedToken}`) {
        wss.handleUpgrade(req, socket, head, (ws) => wss.emit("connection", ws, req));
        return;
      }
      socket.write("HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n");
      socket.destroy();
    });

    wss.on("connection", (ws) => {
      ws.send(JSON.stringify({ type: "state.snapshot", payload: makeSnapshot() }));
    });

    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", () => resolve()));
    const { port } = server.address() as AddressInfo;

    cleanups.push(async () => {
      for (const ws of wss.clients) ws.terminate();
      await new Promise<void>((resolve) => wss.close(() => resolve()));
      await new Promise<void>((resolve) => server.close(() => resolve()));
    });

    return { hostUrl: `http://127.0.0.1:${port}`, wss };
  }

  it("auto-authenticates on loopback via local token and merges WS events", async () => {
    const mock = await startMockServer({
      localToken: "local-auto-token",
      pairedToken: "paired-token",
      pin: "654321",
    });

    let saved: GlobalSettings = {};
    const reasons: StateChangeReason[] = [];
    const manager = new ConnectionManager({
      saveGlobalSettings: async (s) => {
        saved = s;
      },
      readLocalTokenFn: async () => "local-auto-token",
      wsOptions: { pingIntervalMs: 0, initialReconnectDelayMs: 25, maxReconnectDelayMs: 50, jitterRatio: 0 },
    });
    cleanups.push(() => manager.disconnect());
    manager.subscribe((_state, reason) => reasons.push(reason));

    await manager.initialize({ host: mock.hostUrl });
    await waitFor(() => manager.state.status === "connected" && manager.state.snapshot !== null);

    expect(manager.state.authSource).toBe("local-file");
    expect(saved).toEqual({});

    const nextPreset = { ...makeSnapshot().currentPreset!, id: "preset-2", title: "Neon Drift" };
    for (const ws of mock.wss.clients) {
      ws.send(JSON.stringify({ type: "preset.changed", payload: { currentPreset: nextPreset, historyIndex: 1, transition: "soft" } }));
      ws.send(JSON.stringify({ type: "metrics.updated", payload: { renderFps: 59.9, gpuFrameMs: 4.8, ndiReceiverCount: 2, droppedFrames: 0 } }));
      ws.send(JSON.stringify({ type: "playback.updated", payload: { ...makeSnapshot().playback, isPresetLocked: true } }));
    }

    await waitFor(
      () =>
        manager.state.snapshot?.currentPreset?.id === "preset-2" &&
        manager.state.snapshot?.video.ndi.receiverCount === 2 &&
        manager.state.snapshot?.playback.isPresetLocked === true,
    );

    expect(reasons).toContain("preset");
    expect(reasons).toContain("metrics");
    expect(reasons).toContain("playback");
  });

  it("pairs with 6-digit PIN, persists Bearer token, and reconnects as paired client", async () => {
    const mock = await startMockServer({
      localToken: "local-auto-token",
      pairedToken: "paired-token-xyz",
      pin: "135790",
    });

    let saved: GlobalSettings = {};
    const manager = new ConnectionManager({
      saveGlobalSettings: async (s) => {
        saved = s;
      },
      readLocalTokenFn: async () => null,
      wsOptions: { pingIntervalMs: 0, initialReconnectDelayMs: 25, maxReconnectDelayMs: 50, jitterRatio: 0 },
    });
    cleanups.push(() => manager.disconnect());

    await manager.initialize({ host: mock.hostUrl });
    expect(manager.state.status).toBe("unauthorized");

    const pairResp = await manager.pairWithPin({ host: mock.hostUrl, pin: "135790", clientName: "Deck+" });
    expect(pairResp.token).toBe("paired-token-xyz");
    expect(saved.token).toBe("paired-token-xyz");
    expect(saved.clientId).toBe("sd-client-1");

    await waitFor(() => manager.state.status === "connected" && manager.state.authSource === "paired");
    expect(manager.state.serverName).toBe("Studio Mac — AcidScope");
  });

  it("retries missing local.token on loopback and connects automatically once created", async () => {
    const mock = await startMockServer({
      localToken: "delayed-local-token",
      pairedToken: "paired-token",
      pin: "123456",
    });

    let token: string | null = null;
    const manager = new ConnectionManager({
      saveGlobalSettings: async () => {},
      readLocalTokenFn: async () => token,
      localTokenRetryIntervalMs: 30,
      wsOptions: { pingIntervalMs: 0, initialReconnectDelayMs: 25, maxReconnectDelayMs: 50, jitterRatio: 0 },
    });
    cleanups.push(() => manager.disconnect());

    await manager.initialize({ host: mock.hostUrl });
    expect(manager.state.status).toBe("unauthorized");

    token = "delayed-local-token";
    await waitFor(() => manager.state.status === "connected" && manager.state.authSource === "local-file");
    expect(manager.state.snapshot).not.toBeNull();
  });

  it("starts WebSocket when lazy REST getToken discovers a local token while disconnected", async () => {
    const mock = await startMockServer({
      localToken: "lazy-local-token",
      pairedToken: "paired-token",
      pin: "123456",
    });

    let token: string | null = null;
    const manager = new ConnectionManager({
      saveGlobalSettings: async () => {},
      readLocalTokenFn: async () => token,
      localTokenRetryIntervalMs: 0,
      wsOptions: { pingIntervalMs: 0, initialReconnectDelayMs: 25, maxReconnectDelayMs: 50, jitterRatio: 0 },
    });
    cleanups.push(() => manager.disconnect());

    await manager.initialize({ host: mock.hostUrl });
    expect(manager.state.status).toBe("unauthorized");

    token = "lazy-local-token";
    const snapshot = await manager.client.getState();
    expect(snapshot.serverId).toBe("server-123");

    await waitFor(() => manager.state.status === "connected" && manager.state.authSource === "local-file");
  });

  it("clears stale serverName and serverId when switching to a different host", async () => {
    const mock = await startMockServer({
      localToken: "local-token",
      pairedToken: "paired-token",
      pin: "123456",
    });

    const manager = new ConnectionManager({
      saveGlobalSettings: async () => {},
      readLocalTokenFn: async () => null,
      localTokenRetryIntervalMs: 0,
      wsOptions: { pingIntervalMs: 0 },
    });
    cleanups.push(() => manager.disconnect());

    await manager.initialize({
      host: mock.hostUrl,
      token: "paired-token",
      serverId: "old-server-id",
      serverName: "Old Studio Mac",
    });
    expect(manager.state.serverName).toBe("Old Studio Mac");
    expect(manager.state.serverId).toBe("old-server-id");

    await manager.saveConnectionSettings("http://192.168.1.99:8765");
    expect(manager.state.serverName).toBeUndefined();
    expect(manager.state.serverId).toBeUndefined();
    expect(manager.state.snapshot).toBeNull();
  });
});
