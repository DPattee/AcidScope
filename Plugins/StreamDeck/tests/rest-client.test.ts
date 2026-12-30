import http from "node:http";
import type { AddressInfo } from "node:net";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { AcidScopeApiError, AcidScopeRestClient } from "../src/api/rest-client.js";
import { makeSnapshot } from "./fixtures.js";

function readBody(req: http.IncomingMessage): Promise<string> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    req.on("data", (c: Buffer) => chunks.push(c));
    req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
    req.on("error", reject);
  });
}

describe("AcidScopeRestClient", () => {
  const validToken = "valid-bearer-token";
  let server: http.Server;
  let baseUrl: string;
  let returnNoFrame = false;
  let lastRequest: { method?: string; url?: string; auth?: string; body?: unknown } = {};
  let failedPairCount = 0;

  beforeEach(async () => {
    returnNoFrame = false;
    lastRequest = {};
    failedPairCount = 0;

    server = http.createServer(async (req, res) => {
      const url = req.url ?? "/";
      const method = req.method ?? "GET";
      const auth = req.headers.authorization;
      const rawBody = await readBody(req);
      let body: unknown = undefined;
      if (rawBody) {
        body = JSON.parse(rawBody);
      }
      lastRequest = { method, url, auth, body };

      const sendJson = (status: number, payload: unknown) => {
        res.writeHead(status, { "Content-Type": "application/json" });
        res.end(JSON.stringify(payload));
      };

      if (method === "GET" && url === "/api/v1/health") {
        sendJson(200, {
          serverId: "server-123",
          serverName: "Mock AcidScope",
          version: "1.0",
          apiVersion: 1,
          authRequired: true,
        });
        return;
      }

      if (method === "POST" && url === "/api/v1/auth/pair") {
        const pairReq = body as { pin?: string; clientName?: string; clientType?: string };
        if (pairReq.pin === "482910" && pairReq.clientType === "cli") {
          sendJson(201, {
            clientId: "client-1",
            token: validToken,
            serverId: "server-123",
            serverName: "Mock AcidScope",
          });
          return;
        }
        failedPairCount += 1;
        if (failedPairCount >= 2) {
          sendJson(429, { error: "Locked", code: "too_many_attempts", message: "Too many failed pairing attempts." });
          return;
        }
        sendJson(401, { error: "Invalid PIN", code: "invalid_pin", message: "Invalid PIN. 1 attempt(s) remaining." });
        return;
      }

      if (auth !== `Bearer ${validToken}`) {
        sendJson(401, { error: "Unauthorized", code: "unauthorized", message: "Missing or invalid Bearer token." });
        return;
      }

      if (method === "GET" && url === "/api/v1/state") {
        sendJson(200, makeSnapshot());
        return;
      }

      if (method === "POST" && url === "/api/v1/visualizer/start") {
        const payload = (body ?? {}) as { local?: boolean; ndi?: boolean };
        const snap = makeSnapshot();
        snap.video.local.enabled = payload.local ?? true;
        snap.video.ndi.enabled = payload.ndi ?? false;
        sendJson(200, snap);
        return;
      }

      if (method === "POST" && url === "/api/v1/visualizer/stop") {
        const snap = makeSnapshot();
        snap.video.local.enabled = false;
        snap.video.ndi.enabled = false;
        sendJson(200, snap);
        return;
      }

      if (method === "GET" && url.startsWith("/api/v1/presets")) {
        sendJson(200, {
          items: [makeSnapshot().currentPreset],
          totalCount: 1,
          limit: 50,
          offset: 0,
        });
        return;
      }

      if (
        method === "POST" &&
        ["/api/v1/presets/select", "/api/v1/presets/next", "/api/v1/presets/previous", "/api/v1/presets/random"].includes(url)
      ) {
        sendJson(200, makeSnapshot());
        return;
      }

      if (method === "GET" && url === "/api/v1/playlists") {
        sendJson(200, [{ id: "pl-1", slug: "chill", name: "Chill", presetIds: ["preset-abc123"], createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z" }]);
        return;
      }

      if (method === "GET" && url === "/api/v1/tags") {
        sendJson(200, [{ tag: "retro", count: 4 }]);
        return;
      }

      if (method === "PATCH" && url === "/api/v1/playback") {
        const patch = body as Partial<ReturnType<typeof makeSnapshot>["playback"]>;
        sendJson(200, { ...makeSnapshot().playback, ...patch });
        return;
      }

      if (method === "PUT" && url === "/api/v1/audio/mute") {
        const reqBody = body as { isMuted: boolean };
        const audio = makeSnapshot().audio;
        audio.settings.isMuted = reqBody.isMuted;
        sendJson(200, audio);
        return;
      }

      if (method === "GET" && url.startsWith("/api/v1/snapshot.jpg")) {
        if (returnNoFrame) {
          sendJson(503, { error: "No frame", code: "no_frame", message: "No rendered frame is available yet." });
          return;
        }
        const jpeg = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0xff, 0xd9]);
        res.writeHead(200, { "Content-Type": "image/jpeg" });
        res.end(jpeg);
        return;
      }

      sendJson(404, { error: "Not Found" });
    });

    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", () => resolve()));
    const { port } = server.address() as AddressInfo;
    baseUrl = `http://127.0.0.1:${port}`;
  });

  afterEach(async () => {
    await new Promise<void>((resolve) => server.close(() => resolve()));
  });

  it("calls /health without Authorization header and rejects protected routes without token", async () => {
    const anon = new AcidScopeRestClient({ baseUrl, getToken: async () => null });
    const health = await anon.health();
    expect(health.serverName).toBe("Mock AcidScope");
    expect(lastRequest.auth).toBeUndefined();

    await expect(anon.getState()).rejects.toMatchObject({ status: 401, isUnauthorized: true });
  });

  it("handles pairing success, 401 invalid PIN, and 429 rate limit", async () => {
    const client = new AcidScopeRestClient({ baseUrl, getToken: async () => null });
    const pairResp = await client.pair({
      pin: "482910",
      clientName: "Elgato Stream Deck",
      clientType: "cli",
    });
    expect(pairResp.token).toBe(validToken);
    expect(lastRequest.auth).toBeUndefined();

    await expect(
      client.pair({ pin: "000000", clientName: "SD", clientType: "cli" }),
    ).rejects.toMatchObject({ status: 401, code: "invalid_pin", isUnauthorized: true });

    await expect(
      client.pair({ pin: "000000", clientName: "SD", clientType: "cli" }),
    ).rejects.toMatchObject({ status: 429, code: "too_many_attempts", isRateLimited: true });
  });

  it("exercises all REST endpoints with Bearer auth", async () => {
    const client = new AcidScopeRestClient({ baseUrl, getToken: async () => validToken });

    await client.getState();
    expect(lastRequest.auth).toBe(`Bearer ${validToken}`);

    await client.startVisualizer({ local: false, ndi: true });
    expect(lastRequest.body).toEqual({ local: false, ndi: true });

    await client.stopVisualizer({});
    expect(lastRequest.url).toBe("/api/v1/visualizer/stop");

    const presets = await client.listPresets({ q: "acid", favoritesOnly: true, tag: "retro", playlistId: "pl-1", limit: 25, offset: 5 });
    expect(presets.totalCount).toBe(1);
    expect(lastRequest.url).toContain("q=acid");
    expect(lastRequest.url).toContain("favoritesOnly=true");
    expect(lastRequest.url).toContain("tag=retro");
    expect(lastRequest.url).toContain("playlistId=pl-1");
    expect(lastRequest.url).toContain("limit=25");
    expect(lastRequest.url).toContain("offset=5");

    await client.selectPreset({ presetId: "acid-plasma-vortex", transition: "hard" });
    expect(lastRequest.body).toEqual({ presetId: "acid-plasma-vortex", transition: "hard" });

    await client.nextPreset("hard");
    expect(lastRequest.body).toEqual({ transition: "hard" });

    await client.previousPreset("soft");
    expect(lastRequest.body).toEqual({ transition: "soft" });

    await client.randomPreset({ favoritesOnly: true, tag: "retro", transition: "soft" });
    expect(lastRequest.body).toEqual({ favoritesOnly: true, tag: "retro", transition: "soft" });

    expect((await client.listPlaylists())[0].name).toBe("Chill");
    expect((await client.listTags())[0].tag).toBe("retro");

    const playback = await client.patchPlayback({ beatSensitivity: 1.8, isPresetLocked: true });
    expect(playback.beatSensitivity).toBe(1.8);
    expect(playback.isPresetLocked).toBe(true);

    const audio = await client.setAudioMuted(true);
    expect(audio.settings.isMuted).toBe(true);

    const jpeg = await client.fetchSnapshotJPEG(144);
    expect(jpeg[0]).toBe(0xff);
    expect(jpeg[1]).toBe(0xd8);
    expect(lastRequest.url).toBe("/api/v1/snapshot.jpg?width=144");

    returnNoFrame = true;
    try {
      await client.fetchSnapshotJPEG(144);
      expect.unreachable("Expected 503");
    } catch (err) {
      expect(err).toBeInstanceOf(AcidScopeApiError);
      expect((err as AcidScopeApiError).isNoFrame).toBe(true);
    }
  });
});
