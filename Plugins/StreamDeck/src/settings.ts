import type { JsonObject } from "@elgato/utils";

export const DEFAULT_HOST = "http://127.0.0.1:8765";
export const DEFAULT_CLIENT_NAME = "Elgato Stream Deck";
export const PLUGIN_UUID = "com.acidscope.streamdeck";

export const ACTION_UUIDS = {
  presetNext: `${PLUGIN_UUID}.preset-next`,
  presetPrev: `${PLUGIN_UUID}.preset-prev`,
  presetRandom: `${PLUGIN_UUID}.preset-random`,
  presetSelect: `${PLUGIN_UUID}.preset-select`,
  nowPlaying: `${PLUGIN_UUID}.now-playing`,
  playbackLock: `${PLUGIN_UUID}.playback-lock`,
  playbackPause: `${PLUGIN_UUID}.playback-pause`,
  audioMute: `${PLUGIN_UUID}.audio-mute`,
  visualizerPower: `${PLUGIN_UUID}.visualizer-power`,
  outputLocal: `${PLUGIN_UUID}.output-local`,
  outputNdi: `${PLUGIN_UUID}.output-ndi`,
  dialBeatSensitivity: `${PLUGIN_UUID}.dial-beat-sensitivity`,
  dialPresetDuration: `${PLUGIN_UUID}.dial-preset-duration`,
} as const;

export type ActionUUID = (typeof ACTION_UUIDS)[keyof typeof ACTION_UUIDS];

export type GlobalSettings = JsonObject & {
  host?: string;
  token?: string;
  clientName?: string;
  clientId?: string;
  serverId?: string;
  serverName?: string;
};

export type TransitionSetting = "soft" | "hard";

export type PresetStepSettings = JsonObject & {
  transition?: TransitionSetting;
};

export type RandomPresetSettings = JsonObject & {
  transition?: TransitionSetting;
  favoritesOnly?: boolean;
  tag?: string;
  playlistId?: string;
};

export type SelectPresetSettings = JsonObject & {
  presetId?: string;
  presetTitle?: string;
  transition?: TransitionSetting;
  showTitle?: boolean;
};

export type VisualizerPowerSettings = JsonObject & {
  startLocal?: boolean;
  startNdi?: boolean;
};

export type NowPlayingPressAction = "next" | "lock" | "refresh";

export type NowPlayingSettings = JsonObject & {
  showThumbnail?: boolean;
  refreshIntervalMs?: number;
  pressAction?: NowPlayingPressAction;
};

export type KeypadStepperMode = "increase" | "decrease" | "reset";

export type DialSettings = JsonObject & {
  step?: number;
  keypadMode?: KeypadStepperMode;
  touchAction?: "lock" | "reset";
};

/**
 * Normalizes a user-provided AcidScope host string into an HTTP(S) base URL
 * with no trailing slash. Defaults to `http://127.0.0.1:8765`.
 */
export function normalizeHostUrl(raw?: string | null): string {
  const trimmed = (raw ?? "").trim();
  if (!trimmed) {
    return DEFAULT_HOST;
  }

  let candidate = trimmed;
  if (!/^https?:\/\//i.test(candidate)) {
    if (/^ws:\/\//i.test(candidate)) {
      candidate = `http://${candidate.slice(5)}`;
    } else if (/^wss:\/\//i.test(candidate)) {
      candidate = `https://${candidate.slice(6)}`;
    } else {
      candidate = `http://${candidate}`;
    }
  }

  const parsed = new URL(candidate);
  const path = parsed.pathname.replace(/\/+$/, "");
  const base = `${parsed.protocol}//${parsed.host}${path === "/" ? "" : path}`;
  return base.replace(/\/+$/, "");
}

/**
 * Converts an HTTP(S) AcidScope base URL into its WebSocket `/api/v1/ws` endpoint.
 */
export function toWebSocketUrl(hostUrl: string): string {
  const normalized = normalizeHostUrl(hostUrl);
  const parsed = new URL(normalized);
  parsed.protocol = parsed.protocol === "https:" ? "wss:" : "ws:";
  parsed.pathname = `${parsed.pathname.replace(/\/+$/, "")}/api/v1/ws`;
  parsed.search = "";
  parsed.hash = "";
  return parsed.toString();
}
