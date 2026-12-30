import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import {
  isLoopbackHost,
  readLocalToken,
  resolveLocalTokenPath,
} from "../src/api/local-token.js";
import { normalizeHostUrl, toWebSocketUrl } from "../src/settings.js";

describe("local-token & URL normalization", () => {
  const tempDirs: string[] = [];

  afterEach(async () => {
    for (const dir of tempDirs.splice(0)) {
      await rm(dir, { recursive: true, force: true });
    }
  });

  it("normalizes host URLs and converts them to WebSocket URLs", () => {
    expect(normalizeHostUrl()).toBe("http://127.0.0.1:8765");
    expect(normalizeHostUrl("192.168.1.42:8765")).toBe("http://192.168.1.42:8765");
    expect(normalizeHostUrl("https://studio.local:9000/")).toBe("https://studio.local:9000");
    expect(toWebSocketUrl("http://127.0.0.1:8765/")).toBe("ws://127.0.0.1:8765/api/v1/ws");
    expect(toWebSocketUrl("https://studio.local:9000")).toBe("wss://studio.local:9000/api/v1/ws");
  });

  it("detects loopback hosts accurately", () => {
    expect(isLoopbackHost("http://127.0.0.1:8765")).toBe(true);
    expect(isLoopbackHost("http://localhost:8765")).toBe(true);
    expect(isLoopbackHost("http://[::1]:8765")).toBe(true);
    expect(isLoopbackHost("http://127.0.0.5:8765")).toBe(true);
    expect(isLoopbackHost("http://[::ffff:127.0.0.1]:8765")).toBe(true);
    expect(isLoopbackHost("http://192.168.1.20:8765")).toBe(false);
    expect(isLoopbackHost("http://studio.local:8765")).toBe(false);
  });

  it("resolves local token path according to platform and XDG_CONFIG_HOME", () => {
    expect(
      resolveLocalTokenPath({ platform: "darwin", env: {}, homeDir: "/Users/test" }),
    ).toBe(path.join("/Users/test", ".config", "acidscope", "local.token"));

    expect(
      resolveLocalTokenPath({
        platform: "linux",
        env: { XDG_CONFIG_HOME: "/custom/xdg" },
        homeDir: "/home/test",
      }),
    ).toBe(path.join("/custom/xdg", "acidscope", "local.token"));

    expect(
      resolveLocalTokenPath({ platform: "win32", env: {}, homeDir: "C:\\Users\\test" }),
    ).toBeNull();
  });

  it("reads and trims local token file, returning null when missing or empty", async () => {
    const dir = await mkdtemp(path.join(os.tmpdir(), "acidscope-sd-token-"));
    tempDirs.push(dir);
    const tokenDir = path.join(dir, "acidscope");
    await mkdir(tokenDir, { recursive: true });
    const tokenFile = path.join(tokenDir, "local.token");

    expect(await readLocalToken({ platform: "darwin", env: { XDG_CONFIG_HOME: dir } })).toBeNull();

    await writeFile(tokenFile, "  secret-local-token-abc\n", "utf8");
    expect(await readLocalToken({ platform: "darwin", env: { XDG_CONFIG_HOME: dir } })).toBe(
      "secret-local-token-abc",
    );

    await writeFile(tokenFile, "   \n", "utf8");
    expect(await readLocalToken({ platform: "darwin", env: { XDG_CONFIG_HOME: dir } })).toBeNull();

    expect(await readLocalToken({ platform: "win32", env: { XDG_CONFIG_HOME: dir } })).toBeNull();
  });
});
