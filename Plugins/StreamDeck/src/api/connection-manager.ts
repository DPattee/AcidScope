import {
  DEFAULT_CLIENT_NAME,
  DEFAULT_HOST,
  type GlobalSettings,
  normalizeHostUrl,
} from "../settings.js";
import { isLoopbackHost, readLocalToken } from "./local-token.js";
import { AcidScopeRestClient } from "./rest-client.js";
import type {
  AppStateSnapshot,
  AudioState,
  HealthResponse,
  PairingResponse,
  PlaybackState,
  PresetPlaylist,
  WebSocketEvent,
} from "./types.js";
import { AcidScopeWebSocketClient, type WSConnectionStatus } from "./ws-client.js";

export type AuthSource = "paired" | "local-file" | "none";

export type ConnectionStatus = WSConnectionStatus;

export interface ConnectionState {
  status: ConnectionStatus;
  host: string;
  authSource: AuthSource;
  clientName: string;
  serverName?: string;
  serverId?: string;
  lastError?: string;
  snapshot: AppStateSnapshot | null;
  playlists: PresetPlaylist[];
}

export type StateChangeReason =
  | "status"
  | "snapshot"
  | "preset"
  | "playback"
  | "audio"
  | "video"
  | "metrics"
  | "playlists"
  | "settings";

export type StateListener = (state: ConnectionState, reason: StateChangeReason) => void;

export interface ConnectionManagerOptions {
  saveGlobalSettings: (settings: GlobalSettings) => Promise<void>;
  readLocalTokenFn?: () => Promise<string | null>;
  localTokenRetryIntervalMs?: number;
  fetchImpl?: typeof fetch;
  logger?: {
    debug(msg: string): void;
    info(msg: string): void;
    warn(msg: string): void;
    error(msg: string): void;
  };
  wsOptions?: {
    pingIntervalMs?: number;
    pongTimeoutMs?: number;
    initialReconnectDelayMs?: number;
    maxReconnectDelayMs?: number;
    jitterRatio?: number;
  };
}

export class ConnectionManager {
  private readonly saveGlobalSettings: (settings: GlobalSettings) => Promise<void>;
  private readonly readLocalTokenFn: () => Promise<string | null>;
  private readonly localTokenRetryIntervalMs: number;
  private readonly fetchImpl?: typeof fetch;
  private readonly logger?: ConnectionManagerOptions["logger"];
  private readonly wsOptions: NonNullable<ConnectionManagerOptions["wsOptions"]>;

  private globalSettings: GlobalSettings = {};
  private resolvedToken: string | null = null;
  private authSource: AuthSource = "none";
  private retriedLocalTokenOn401 = false;
  private started = false;
  private localTokenRetryTimer: ReturnType<typeof setTimeout> | null = null;

  private wsClient: AcidScopeWebSocketClient | null = null;
  private restClient: AcidScopeRestClient;

  private status: ConnectionStatus = "disconnected";
  private serverName?: string;
  private serverId?: string;
  private lastError?: string;
  private snapshot: AppStateSnapshot | null = null;
  private playlists: PresetPlaylist[] = [];

  private readonly listeners = new Set<StateListener>();
  private generation = 0;

  constructor(options: ConnectionManagerOptions) {
    this.saveGlobalSettings = options.saveGlobalSettings;
    this.readLocalTokenFn = options.readLocalTokenFn ?? (() => readLocalToken());
    this.localTokenRetryIntervalMs = options.localTokenRetryIntervalMs ?? 2000;
    this.fetchImpl = options.fetchImpl;
    this.logger = options.logger;
    this.wsOptions = options.wsOptions ?? {};
    this.restClient = this.createRestClient(DEFAULT_HOST);
  }

  get host(): string {
    return this.safeNormalizeHost(this.globalSettings.host);
  }

  get clientName(): string {
    const trimmed = this.globalSettings.clientName?.trim();
    return trimmed && trimmed.length > 0 ? trimmed : DEFAULT_CLIENT_NAME;
  }

  get state(): ConnectionState {
    return {
      status: this.status,
      host: this.host,
      authSource: this.authSource,
      clientName: this.clientName,
      serverName: this.serverName ?? this.snapshot?.serverName ?? this.globalSettings.serverName,
      serverId: this.serverId ?? this.snapshot?.serverId ?? this.globalSettings.serverId,
      lastError: this.lastError,
      snapshot: this.snapshot,
      playlists: this.playlists,
    };
  }

  get client(): AcidScopeRestClient {
    return this.restClient;
  }

  getCurrentGlobalSettings(): GlobalSettings {
    return { ...this.globalSettings };
  }

  subscribe(listener: StateListener): () => void {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  }

  async initialize(settings: GlobalSettings): Promise<void> {
    this.started = true;
    await this.applyGlobalSettings(settings, { forceReconnect: true });
  }

  async applyGlobalSettings(
    settings: GlobalSettings,
    options: { forceReconnect?: boolean } = {},
  ): Promise<void> {
    const prevHost = this.host;
    const prevToken = this.globalSettings.token ?? "";
    this.globalSettings = { ...settings };

    const nextHost = this.host;
    const nextToken = this.globalSettings.token ?? "";
    const hostChanged = prevHost !== nextHost;
    if (hostChanged) {
      this.serverName = this.globalSettings.serverName;
      this.serverId = this.globalSettings.serverId;
    } else {
      this.serverName = this.globalSettings.serverName ?? this.serverName;
      this.serverId = this.globalSettings.serverId ?? this.serverId;
    }

    const changed = hostChanged || prevToken !== nextToken;
    if (changed || !this.restClient) {
      this.restClient = this.createRestClient(nextHost);
    }

    if (changed) {
      this.snapshot = null;
      this.playlists = [];
      this.notify("settings");
    }

    if (this.started && (options.forceReconnect || changed)) {
      await this.reconnect();
    }
  }

  async saveConnectionSettings(hostInput: string, clientNameInput?: string): Promise<void> {
    const normalizedHost = normalizeHostUrl(hostInput);
    const prevHost = this.host;
    const updated: GlobalSettings = {
      ...this.globalSettings,
      host: normalizedHost,
      clientName: clientNameInput?.trim() || this.clientName,
    };
    // Clear paired token if switching to a different host.
    if (prevHost !== normalizedHost) {
      delete updated.token;
      delete updated.clientId;
      delete updated.serverId;
      delete updated.serverName;
    }
    await this.saveGlobalSettings(updated);
    await this.applyGlobalSettings(updated, { forceReconnect: true });
  }

  async testConnection(hostInput?: string): Promise<HealthResponse> {
    const targetHost = hostInput ? normalizeHostUrl(hostInput) : this.host;
    const tempClient = this.createRestClient(targetHost);
    return tempClient.health();
  }

  async pairWithPin(params: {
    host?: string;
    pin: string;
    clientName?: string;
  }): Promise<PairingResponse> {
    const targetHost = params.host ? normalizeHostUrl(params.host) : this.host;
    const clientName = params.clientName?.trim() || this.clientName;
    const pairClient = this.createRestClient(targetHost);

    // AcidScopeProtocol ClientType currently supports ios | cli | widget | mac.
    const response = await pairClient.pair({
      pin: params.pin.trim(),
      clientName,
      clientType: "cli",
    });

    const updated: GlobalSettings = {
      ...this.globalSettings,
      host: targetHost,
      token: response.token,
      clientName,
      clientId: response.clientId,
      serverId: response.serverId,
      serverName: response.serverName,
    };
    this.serverId = response.serverId;
    this.serverName = response.serverName;
    this.lastError = undefined;
    await this.saveGlobalSettings(updated);
    await this.applyGlobalSettings(updated, { forceReconnect: true });
    return response;
  }

  async unpair(): Promise<void> {
    const updated: GlobalSettings = {
      ...this.globalSettings,
      host: this.host,
      clientName: this.clientName,
    };
    delete updated.token;
    delete updated.clientId;
    delete updated.serverId;
    delete updated.serverName;
    this.serverId = undefined;
    this.serverName = undefined;
    this.snapshot = null;
    this.playlists = [];
    await this.saveGlobalSettings(updated);
    await this.applyGlobalSettings(updated, { forceReconnect: true });
  }

  async reconnect(): Promise<void> {
    const gen = ++this.generation;
    this.clearLocalTokenRetryTimer();
    this.teardownSocket();
    this.retriedLocalTokenOn401 = false;

    const host = this.host;
    this.restClient = this.createRestClient(host);

    const { token, source } = await this.resolveToken(host);
    if (gen !== this.generation) {
      return;
    }

    this.resolvedToken = token;
    this.authSource = source;

    if (!token) {
      const loopback = isLoopbackHost(host);
      this.status = "unauthorized";
      this.lastError = loopback
        ? "No local token found. Start AcidScope or pair with a 6-digit PIN."
        : "Not paired. Enter the 6-digit PIN shown in AcidScope.";
      this.notify("status");
      if (loopback && this.started && this.localTokenRetryIntervalMs > 0) {
        this.scheduleLocalTokenRetry(gen);
      }
      return;
    }

    this.lastError = undefined;
    const wsClient = new AcidScopeWebSocketClient({
      hostUrl: host,
      token,
      channels: ["state", "metrics"],
      ...this.wsOptions,
      onStatusChange: (wsStatus, detail) => {
        if (gen !== this.generation) {
          return;
        }
        void this.handleWebSocketStatus(gen, wsStatus, detail);
      },
      onEvent: (event) => {
        if (gen !== this.generation) {
          return;
        }
        this.applyWebSocketEvent(event);
      },
    });
    this.wsClient = wsClient;
    wsClient.connect();
  }

  disconnect(): void {
    this.generation += 1;
    this.started = false;
    this.clearLocalTokenRetryTimer();
    this.teardownSocket();
    this.status = "disconnected";
    this.notify("status");
  }

  /**
   * Immediately applies a REST snapshot response so keys/dials update without
   * waiting for the WebSocket fan-out frame.
   */
  applySnapshot(snapshot: AppStateSnapshot): void {
    this.snapshot = snapshot;
    this.serverName = snapshot.serverName;
    this.serverId = snapshot.serverId;
    this.notify("snapshot");
  }

  applyPlayback(playback: PlaybackState): void {
    if (!this.snapshot) {
      return;
    }
    this.snapshot = { ...this.snapshot, playback };
    this.notify("playback");
  }

  applyAudio(audio: AudioState): void {
    if (!this.snapshot) {
      return;
    }
    this.snapshot = { ...this.snapshot, audio };
    this.notify("audio");
  }

  private async handleWebSocketStatus(
    gen: number,
    wsStatus: WSConnectionStatus,
    detail?: string,
  ): Promise<void> {
    if (wsStatus === "unauthorized" && this.authSource === "local-file") {
      if (!this.retriedLocalTokenOn401) {
        this.retriedLocalTokenOn401 = true;
        const freshToken = await this.readLocalTokenFn();
        if (gen !== this.generation) {
          return;
        }
        if (freshToken && freshToken !== this.resolvedToken) {
          this.logger?.info("Reloaded rotated local AcidScope auth token.");
          this.resolvedToken = freshToken;
          this.wsClient?.updateConfig(this.host, freshToken);
          return;
        }
      }
      if (this.started && this.localTokenRetryIntervalMs > 0) {
        this.scheduleLocalTokenRetry(gen);
      }
    }

    this.status = wsStatus;
    if (wsStatus === "connected") {
      this.lastError = undefined;
      this.retriedLocalTokenOn401 = false;
    } else if (wsStatus === "unauthorized") {
      this.lastError = this.authSource === "paired"
        ? "Token rejected or revoked. Pair again with a new 6-digit PIN."
        : "Local token rejected. Restart AcidScope or pair with a PIN.";
    } else if (wsStatus === "error") {
      this.lastError = detail;
    }
    this.notify("status");
  }

  private applyWebSocketEvent(event: WebSocketEvent): void {
    switch (event.type) {
      case "state.snapshot":
        this.snapshot = event.payload;
        this.serverId = event.payload.serverId;
        this.serverName = event.payload.serverName;
        this.notify("snapshot");
        break;
      case "preset.changed":
        if (this.snapshot) {
          this.snapshot = {
            ...this.snapshot,
            currentPreset: event.payload.currentPreset,
            historyIndex: event.payload.historyIndex,
          };
          this.notify("preset");
        }
        break;
      case "playback.updated":
        if (this.snapshot) {
          this.snapshot = {
            ...this.snapshot,
            playback: event.payload,
          };
          this.notify("playback");
        }
        break;
      case "audio.updated":
        if (this.snapshot) {
          this.snapshot = {
            ...this.snapshot,
            audio: event.payload,
          };
          this.notify("audio");
        }
        break;
      case "video.updated":
        if (this.snapshot) {
          this.snapshot = {
            ...this.snapshot,
            video: event.payload,
          };
          this.notify("video");
        }
        break;
      case "metrics.updated":
        if (this.snapshot) {
          this.snapshot = {
            ...this.snapshot,
            metrics: event.payload,
            video: {
              ...this.snapshot.video,
              ndi: {
                ...this.snapshot.video.ndi,
                receiverCount: event.payload.ndiReceiverCount,
              },
            },
          };
          this.notify("metrics");
        }
        break;
      case "playlists.updated":
        this.playlists = event.payload;
        this.notify("playlists");
        break;
      case "audio.sources_changed":
      case "audio.levels":
      case "pong":
        break;
    }
  }

  private async resolveToken(host: string): Promise<{ token: string | null; source: AuthSource }> {
    const pairedToken = this.globalSettings.token?.trim();
    if (pairedToken) {
      return { token: pairedToken, source: "paired" };
    }
    if (isLoopbackHost(host)) {
      const localToken = await this.readLocalTokenFn();
      if (localToken) {
        return { token: localToken, source: "local-file" };
      }
    }
    return { token: null, source: "none" };
  }

  private createRestClient(host: string): AcidScopeRestClient {
    return new AcidScopeRestClient({
      baseUrl: host,
      fetchImpl: this.fetchImpl,
      getToken: async () => {
        if (this.resolvedToken) {
          return this.resolvedToken;
        }
        const resolved = await this.resolveToken(this.host);
        this.resolvedToken = resolved.token;
        this.authSource = resolved.source;
        if (resolved.token && this.started && !this.wsClient) {
          void this.reconnect();
        }
        return resolved.token;
      },
    });
  }

  private scheduleLocalTokenRetry(gen: number): void {
    if (!this.started || gen !== this.generation || this.localTokenRetryIntervalMs <= 0) {
      return;
    }
    this.clearLocalTokenRetryTimer();
    this.localTokenRetryTimer = setTimeout(() => {
      this.localTokenRetryTimer = null;
      void this.pollForLocalToken(gen);
    }, this.localTokenRetryIntervalMs);
  }

  private async pollForLocalToken(gen: number): Promise<void> {
    if (!this.started || gen !== this.generation) {
      return;
    }
    if (!isLoopbackHost(this.host) || this.globalSettings.token?.trim()) {
      return;
    }
    if (this.wsClient && this.wsClient.status !== "unauthorized") {
      return;
    }
    const freshToken = await this.readLocalTokenFn();
    if (!this.started || gen !== this.generation) {
      return;
    }
    if (!isLoopbackHost(this.host) || this.globalSettings.token?.trim()) {
      return;
    }
    if (this.wsClient && this.wsClient.status !== "unauthorized") {
      return;
    }
    if (freshToken && freshToken !== this.resolvedToken) {
      this.logger?.info("Detected local AcidScope auth token; connecting.");
      await this.reconnect();
      return;
    }
    this.scheduleLocalTokenRetry(gen);
  }

  private clearLocalTokenRetryTimer(): void {
    if (this.localTokenRetryTimer) {
      clearTimeout(this.localTokenRetryTimer);
      this.localTokenRetryTimer = null;
    }
  }

  private teardownSocket(): void {
    this.clearLocalTokenRetryTimer();
    if (this.wsClient) {
      const ws = this.wsClient;
      this.wsClient = null;
      ws.disconnect();
    }
  }

  private safeNormalizeHost(raw?: string): string {
    try {
      return normalizeHostUrl(raw);
    } catch {
      return DEFAULT_HOST;
    }
  }

  private notify(reason: StateChangeReason): void {
    const snapshot = this.state;
    for (const listener of this.listeners) {
      try {
        listener(snapshot, reason);
      } catch (error) {
        this.logger?.error(`State listener error: ${error instanceof Error ? error.message : String(error)}`);
      }
    }
  }
}
