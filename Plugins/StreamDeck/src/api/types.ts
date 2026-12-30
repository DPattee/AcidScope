// Mirrors Packages/AcidScopeProtocol JSON contracts (camelCase, ISO-8601 dates).

export type TransitionType = "soft" | "hard";

export type ClientType = "ios" | "cli" | "widget" | "mac";

export interface HealthResponse {
  serverId: string;
  serverName: string;
  version: string;
  apiVersion: number;
  authRequired: boolean;
}

export interface APIErrorResponse {
  error: string;
  code?: string | null;
  message?: string | null;
}

export interface PairingRequest {
  pin: string;
  clientName: string;
  clientType: ClientType;
}

export interface PairingResponse {
  clientId: string;
  token: string;
  serverId: string;
  serverName: string;
}

export interface PresetInfo {
  id: string;
  slug: string;
  title: string;
  author?: string | null;
  folder: string;
  fileName: string;
  isFavorite: boolean;
  isQuarantined: boolean;
  quarantineReason?: string | null;
  tags: string[];
}

export interface PresetListResponse {
  items: PresetInfo[];
  totalCount: number;
  limit: number;
  offset: number;
}

export interface PresetListQuery {
  q?: string;
  favoritesOnly?: boolean;
  tag?: string;
  playlistId?: string;
  limit?: number;
  offset?: number;
}

export interface PresetSelectRequest {
  presetId: string;
  transition?: TransitionType;
}

export interface PresetStepRequest {
  transition?: TransitionType;
}

export interface PresetRandomRequest {
  favoritesOnly?: boolean;
  playlistId?: string;
  tag?: string;
  transition?: TransitionType;
}

export interface PresetPlaylist {
  id: string;
  slug: string;
  name: string;
  presetIds: string[];
  createdAt: string;
  updatedAt: string;
}

export interface ActivePlaylistSelectRequest {
  playlistId: string | null;
}

export interface TagSummary {
  tag: string;
  count: number;
}

export interface PlaybackState {
  isPaused: boolean;
  isPresetLocked: boolean;
  isShuffled: boolean;
  presetDurationSec: number;
  softCutDurationSec: number;
  beatSensitivity: number;
  hardCutEnabled: boolean;
  hardCutSensitivity: number;
  hardCutDurationSec: number;
  meshWidth: number;
  meshHeight: number;
}

export interface PlaybackPatchRequest {
  isPaused?: boolean;
  isPresetLocked?: boolean;
  isShuffled?: boolean;
  presetDurationSec?: number;
  softCutDurationSec?: number;
  beatSensitivity?: number;
}

export type AudioSourceType = "systemTap" | "appTap" | "inputDevice" | "ndi";

export type AudioPermissionStatus = "unknown" | "granted" | "deniedOrSilent" | "unavailable";

export type NDIConnectionState = "disconnected" | "connecting" | "connected" | "reconnecting";

export interface ActiveAudioSource {
  type: AudioSourceType;
  identifier?: string | null;
  displayName: string;
  channelOffset: number;
  sampleRate?: number | null;
  channels?: number | null;
  ndiConnectionState?: NDIConnectionState | null;
}

export interface AudioSettings {
  gainDb: number;
  agcEnabled: boolean;
  isMuted: boolean;
  bassSensitivity: number;
  midSensitivity: number;
  trebleSensitivity: number;
}

export interface AudioState {
  activeSource: ActiveAudioSource;
  settings: AudioSettings;
  systemTapAvailable: boolean;
  permissionStatus: AudioPermissionStatus;
  isSilent: boolean;
}

export interface RunningAudioApp {
  pid: number;
  bundleId?: string | null;
  name: string;
}

export interface AudioInputDevice {
  uid: string;
  name: string;
  channelCount: number;
  sampleRate: number;
  isDefault: boolean;
}

export interface NDISourceDescriptor {
  name: string;
  urlAddress?: string | null;
}

export interface AudioSourcesResponse {
  systemTapAvailable: boolean;
  permissionStatus: AudioPermissionStatus;
  runningApps: RunningAudioApp[];
  inputDevices: AudioInputDevice[];
  ndiSources: NDISourceDescriptor[];
}

export interface AudioMuteRequest {
  isMuted: boolean;
}

export interface AudioLevels {
  rmsL: number;
  rmsR: number;
  peakL: number;
  peakR: number;
  bass: number;
  mid: number;
  treble: number;
  isSilent: boolean;
}

export type LocalDisplayMode = "windowed" | "fullscreen" | "borderlessFullscreen";

export type HUDMode = "auto" | "always" | "off";

export type NDIPixelFormat = "uyvy" | "bgra";

export interface LocalVideoState {
  enabled: boolean;
  mode: LocalDisplayMode;
  displayId?: string | null;
  hudMode: HUDMode;
  fps: number;
}

export interface NDIVideoState {
  enabled: boolean;
  streamName: string;
  groups?: string | null;
  width: number;
  height: number;
  fps: number;
  pixelFormat: NDIPixelFormat;
  includeAudio: boolean;
  hudBurnIn: boolean;
  pauseWhenNoReceivers: boolean;
  receiverCount: number;
}

export interface VideoState {
  local: LocalVideoState;
  ndi: NDIVideoState;
}

export interface VisualizerLifecycleRequest {
  local?: boolean;
  ndi?: boolean;
}

export interface RenderMetrics {
  renderFps: number;
  gpuFrameMs: number;
  ndiReceiverCount: number;
  droppedFrames: number;
}

export interface AppStateSnapshot {
  serverId: string;
  serverName: string;
  updatedAt: string;
  playback: PlaybackState;
  currentPreset?: PresetInfo | null;
  historyIndex: number;
  presetCount: number;
  activePlaylistId?: string | null;
  activePlaylistSlug?: string | null;
  activePlaylistName?: string | null;
  audio: AudioState;
  video: VideoState;
  metrics: RenderMetrics;
}

export type WebSocketChannel = "state" | "audio.levels" | "metrics";

export interface PresetChangedPayload {
  currentPreset: PresetInfo;
  historyIndex: number;
  transition: TransitionType;
}

export type WebSocketEvent =
  | { type: "state.snapshot"; payload: AppStateSnapshot }
  | { type: "preset.changed"; payload: PresetChangedPayload }
  | { type: "playlists.updated"; payload: PresetPlaylist[] }
  | { type: "playback.updated"; payload: PlaybackState }
  | { type: "audio.updated"; payload: AudioState }
  | { type: "audio.sources_changed"; payload: AudioSourcesResponse }
  | { type: "audio.levels"; payload: AudioLevels }
  | { type: "video.updated"; payload: VideoState }
  | { type: "metrics.updated"; payload: RenderMetrics }
  | { type: "pong"; ts: number };

export type WebSocketCommand =
  | { type: "subscribe"; channels: WebSocketChannel[] }
  | { type: "ping"; ts: number };
