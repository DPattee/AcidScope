import { normalizeHostUrl } from "../settings.js";
import type {
  APIErrorResponse,
  AppStateSnapshot,
  AudioState,
  HealthResponse,
  PairingRequest,
  PairingResponse,
  PlaybackPatchRequest,
  PlaybackState,
  PresetListQuery,
  PresetListResponse,
  PresetPlaylist,
  PresetRandomRequest,
  PresetSelectRequest,
  TagSummary,
  TransitionType,
  VisualizerLifecycleRequest,
} from "./types.js";

export class AcidScopeApiError extends Error {
  readonly status: number;
  readonly code?: string;
  readonly apiMessage?: string;

  constructor(status: number, message: string, code?: string, apiMessage?: string) {
    super(message);
    this.name = "AcidScopeApiError";
    this.status = status;
    this.code = code;
    this.apiMessage = apiMessage;
  }

  get isUnauthorized(): boolean {
    return this.status === 401;
  }

  get isRateLimited(): boolean {
    return this.status === 429;
  }

  get isNoFrame(): boolean {
    return this.status === 503;
  }
}

export interface AcidScopeRestClientOptions {
  baseUrl: string;
  getToken: () => Promise<string | null>;
  fetchImpl?: typeof fetch;
  timeoutMs?: number;
}

export class AcidScopeRestClient {
  private readonly baseUrl: string;
  private readonly getToken: () => Promise<string | null>;
  private readonly fetchImpl: typeof fetch;
  private readonly timeoutMs: number;

  constructor(options: AcidScopeRestClientOptions) {
    this.baseUrl = normalizeHostUrl(options.baseUrl);
    this.getToken = options.getToken;
    this.fetchImpl = options.fetchImpl ?? globalThis.fetch;
    this.timeoutMs = options.timeoutMs ?? 5000;
  }

  async health(): Promise<HealthResponse> {
    return this.requestJson<HealthResponse>("GET", "/api/v1/health", { auth: false });
  }

  async pair(request: PairingRequest): Promise<PairingResponse> {
    return this.requestJson<PairingResponse>("POST", "/api/v1/auth/pair", {
      auth: false,
      body: request,
    });
  }

  async getState(): Promise<AppStateSnapshot> {
    return this.requestJson<AppStateSnapshot>("GET", "/api/v1/state");
  }

  async startVisualizer(request?: VisualizerLifecycleRequest): Promise<AppStateSnapshot> {
    return this.requestJson<AppStateSnapshot>("POST", "/api/v1/visualizer/start", {
      body: request ?? {},
    });
  }

  async stopVisualizer(request?: VisualizerLifecycleRequest): Promise<AppStateSnapshot> {
    return this.requestJson<AppStateSnapshot>("POST", "/api/v1/visualizer/stop", {
      body: request ?? {},
    });
  }

  async listPresets(query: PresetListQuery = {}): Promise<PresetListResponse> {
    const params = new URLSearchParams();
    if (query.q !== undefined && query.q.length > 0) params.set("q", query.q);
    if (query.favoritesOnly) params.set("favoritesOnly", "true");
    if (query.tag !== undefined && query.tag.length > 0) params.set("tag", query.tag);
    if (query.playlistId !== undefined && query.playlistId.length > 0) params.set("playlistId", query.playlistId);
    if (query.limit !== undefined) params.set("limit", String(query.limit));
    if (query.offset !== undefined) params.set("offset", String(query.offset));

    const qs = params.toString();
    return this.requestJson<PresetListResponse>("GET", `/api/v1/presets${qs ? `?${qs}` : ""}`);
  }

  async selectPreset(request: PresetSelectRequest): Promise<AppStateSnapshot> {
    return this.requestJson<AppStateSnapshot>("POST", "/api/v1/presets/select", {
      body: {
        presetId: request.presetId,
        transition: request.transition ?? "soft",
      },
    });
  }

  async nextPreset(transition: TransitionType = "soft"): Promise<AppStateSnapshot> {
    return this.requestJson<AppStateSnapshot>("POST", "/api/v1/presets/next", {
      body: { transition },
    });
  }

  async previousPreset(transition: TransitionType = "soft"): Promise<AppStateSnapshot> {
    return this.requestJson<AppStateSnapshot>("POST", "/api/v1/presets/previous", {
      body: { transition },
    });
  }

  async randomPreset(request: PresetRandomRequest = {}): Promise<AppStateSnapshot> {
    return this.requestJson<AppStateSnapshot>("POST", "/api/v1/presets/random", {
      body: request,
    });
  }

  async listPlaylists(): Promise<PresetPlaylist[]> {
    return this.requestJson<PresetPlaylist[]>("GET", "/api/v1/playlists");
  }

  async setActivePlaylist(playlistId: string | null): Promise<AppStateSnapshot> {
    return this.requestJson<AppStateSnapshot>("PUT", "/api/v1/playlists/active", {
      body: { playlistId },
    });
  }

  async listTags(): Promise<TagSummary[]> {
    return this.requestJson<TagSummary[]>("GET", "/api/v1/tags");
  }

  async patchPlayback(patch: PlaybackPatchRequest): Promise<PlaybackState> {
    return this.requestJson<PlaybackState>("PATCH", "/api/v1/playback", {
      body: patch,
    });
  }

  async setAudioMuted(isMuted: boolean): Promise<AudioState> {
    return this.requestJson<AudioState>("PUT", "/api/v1/audio/mute", {
      body: { isMuted },
    });
  }

  async fetchSnapshotJPEG(width = 144): Promise<Buffer> {
    const safeWidth = Math.max(64, Math.min(Math.round(width), 1920));
    const response = await this.performFetch("GET", `/api/v1/snapshot.jpg?width=${safeWidth}`, {
      auth: true,
      accept: "image/jpeg",
    });

    const arrayBuffer = await response.arrayBuffer();
    return Buffer.from(arrayBuffer);
  }

  private async requestJson<T>(
    method: string,
    path: string,
    options: { auth?: boolean; body?: unknown } = {},
  ): Promise<T> {
    const response = await this.performFetch(method, path, {
      auth: options.auth ?? true,
      body: options.body,
      accept: "application/json",
    });

    if (response.status === 204) {
      return undefined as T;
    }

    const text = await response.text();
    if (!text) {
      return undefined as T;
    }
    return JSON.parse(text) as T;
  }

  private async performFetch(
    method: string,
    path: string,
    options: { auth: boolean; body?: unknown; accept: string },
  ): Promise<Response> {
    const headers: Record<string, string> = {
      Accept: options.accept,
    };

    if (options.auth) {
      const token = await this.getToken();
      if (token) {
        headers.Authorization = `Bearer ${token}`;
      }
    }

    let body: string | undefined;
    if (options.body !== undefined) {
      headers["Content-Type"] = "application/json";
      body = JSON.stringify(options.body);
    }

    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.timeoutMs);

    let response: Response;
    try {
      response = await this.fetchImpl(`${this.baseUrl}${path}`, {
        method,
        headers,
        body,
        signal: controller.signal,
      });
    } finally {
      clearTimeout(timer);
    }

    if (!response.ok) {
      throw await this.parseError(response);
    }
    return response;
  }

  private async parseError(response: Response): Promise<AcidScopeApiError> {
    const fallbackMessage = `HTTP ${response.status} ${response.statusText}`.trim();
    try {
      const text = await response.text();
      if (!text) {
        return new AcidScopeApiError(response.status, fallbackMessage);
      }
      const parsed = JSON.parse(text) as Partial<APIErrorResponse>;
      const apiMessage = parsed.message ?? parsed.error ?? undefined;
      const code = parsed.code ?? undefined;
      return new AcidScopeApiError(
        response.status,
        apiMessage ?? fallbackMessage,
        code,
        apiMessage,
      );
    } catch {
      return new AcidScopeApiError(response.status, fallbackMessage);
    }
  }
}
