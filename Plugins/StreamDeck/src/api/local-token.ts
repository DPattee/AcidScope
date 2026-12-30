import { readFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { normalizeHostUrl } from "../settings.js";

export interface LocalTokenOptions {
  env?: NodeJS.ProcessEnv;
  homeDir?: string;
  platform?: NodeJS.Platform;
}

/**
 * Returns true if the given AcidScope host URL targets a loopback interface.
 */
export function isLoopbackHost(hostUrl: string): boolean {
  let hostname: string;
  try {
    hostname = new URL(normalizeHostUrl(hostUrl)).hostname.toLowerCase();
  } catch {
    return false;
  }

  // Strip IPv6 brackets if present.
  const unwrapped = hostname.startsWith("[") && hostname.endsWith("]")
    ? hostname.slice(1, -1)
    : hostname;

  if (unwrapped === "localhost" || unwrapped === "::1" || unwrapped === "0:0:0:0:0:0:0:1") {
    return true;
  }
  if (unwrapped.startsWith("127.") || unwrapped.startsWith("::ffff:127.")) {
    return true;
  }
  // Node's URL parser normalizes IPv4-mapped IPv6 addresses like [::ffff:127.0.0.1] to ::ffff:7f00:1.
  if (unwrapped.startsWith("::ffff:7f")) {
    return true;
  }
  return false;
}

/**
 * Resolves the local auto-auth token path on macOS/Linux.
 * Returns `null` on Windows where AcidScope's local token file is not present.
 */
export function resolveLocalTokenPath(options: LocalTokenOptions = {}): string | null {
  const platform = options.platform ?? process.platform;
  if (platform === "win32") {
    return null;
  }

  const env = options.env ?? process.env;
  const xdg = env.XDG_CONFIG_HOME?.trim();
  const baseDir = xdg ? xdg : path.join(options.homeDir ?? os.homedir(), ".config");
  return path.join(baseDir, "acidscope", "local.token");
}

/**
 * Reads and trims the local AcidScope Bearer token if available.
 * Returns `null` when missing, empty, unreadable, or on Windows.
 */
export async function readLocalToken(options: LocalTokenOptions = {}): Promise<string | null> {
  const tokenPath = resolveLocalTokenPath(options);
  if (!tokenPath) {
    return null;
  }
  try {
    const raw = await readFile(tokenPath, "utf8");
    const trimmed = raw.trim();
    return trimmed.length > 0 ? trimmed : null;
  } catch {
    return null;
  }
}
