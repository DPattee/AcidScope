import {
  action,
  type KeyDownEvent,
  type WillDisappearEvent,
} from "@elgato/streamdeck";
import type { ConnectionManager, ConnectionState, StateChangeReason } from "../api/connection-manager.js";
import { AcidScopeApiError } from "../api/rest-client.js";
import { ACTION_UUIDS, type NowPlayingSettings } from "../settings.js";
import { renderNowPlayingSvg } from "../utils/svg-renderer.js";
import { AcidScopeAction, type ActionInstance, type BaseActionOptions } from "./base-action.js";

const DEFAULT_REFRESH_MS = 2000;
const MIN_REFRESH_MS = 1000;
const MAX_REFRESH_MS = 30_000;
const PRESET_CHANGE_FETCH_DELAY_MS = 350;

@action({ UUID: ACTION_UUIDS.nowPlaying })
export class NowPlayingAction extends AcidScopeAction<NowPlayingSettings> {
  private readonly timers = new Map<string, ReturnType<typeof setInterval>>();
  private readonly timerIntervals = new Map<string, number>();
  private readonly delayTimers = new Map<string, ReturnType<typeof setTimeout>>();
  private readonly lastThumbnails = new Map<string, string | null>();
  private readonly lastPresetIds = new Map<string, string | null>();
  private readonly lastOutputActive = new Map<string, boolean>();
  private readonly inFlightFetches = new Set<string>();

  constructor(connection: ConnectionManager, options: BaseActionOptions = {}) {
    super(connection, options);
  }

  override async onWillDisappear(ev: WillDisappearEvent<NowPlayingSettings>): Promise<void> {
    this.stopTimers(ev.action.id);
    this.lastThumbnails.delete(ev.action.id);
    this.lastPresetIds.delete(ev.action.id);
    this.lastOutputActive.delete(ev.action.id);
    await super.onWillDisappear(ev);
  }

  protected override handlesReason(reason: StateChangeReason): boolean {
    return (
      reason === "status" ||
      reason === "snapshot" ||
      reason === "preset" ||
      reason === "playback" ||
      reason === "video" ||
      reason === "settings"
    );
  }

  override async onKeyDown(ev: KeyDownEvent<NowPlayingSettings>): Promise<void> {
    const settings = this.getSettingsFor(ev.action.id, ev.payload.settings);
    const pressAction = settings.pressAction ?? "next";

    if (pressAction === "refresh") {
      await this.fetchThumbnail(ev.action);
      return;
    }

    if (pressAction === "lock") {
      const currentLocked = this.connection.state.snapshot?.playback.isPresetLocked ?? false;
      await this.runCommand(ev.action, async () => {
        const playback = await this.connection.client.patchPlayback({ isPresetLocked: !currentLocked });
        this.connection.applyPlayback(playback);
      });
      return;
    }

    await this.runCommand(ev.action, async () => {
      const snapshot = await this.connection.client.nextPreset("soft");
      this.connection.applySnapshot(snapshot);
    });
  }

  protected override async syncInstance(
    action: ActionInstance<NowPlayingSettings>,
    state: ConnectionState,
    reason: StateChangeReason,
  ): Promise<void> {
    if (!action.isKey()) {
      return;
    }
    const settings = this.getSettingsFor(action.id);
    const showThumbnail = settings.showThumbnail !== false;
    const connected = state.status === "connected" && state.snapshot !== null;
    const presetId = state.snapshot?.currentPreset?.id ?? null;
    const prevPresetId = this.lastPresetIds.get(action.id) ?? null;
    const outputActive = Boolean(
      state.snapshot && (state.snapshot.video.local.enabled || state.snapshot.video.ndi.enabled),
    );
    const hadOutputState = this.lastOutputActive.has(action.id);
    const prevOutputActive = this.lastOutputActive.get(action.id) ?? false;

    if (!showThumbnail) {
      this.lastThumbnails.delete(action.id);
      const delay = this.delayTimers.get(action.id);
      if (delay) {
        clearTimeout(delay);
        this.delayTimers.delete(action.id);
      }
    } else if (connected) {
      const presetChanged =
        reason === "preset" || (prevPresetId !== null && presetId !== null && presetId !== prevPresetId);
      const outputJustStarted = hadOutputState && outputActive && !prevOutputActive;
      const hasThumbnail = Boolean(this.lastThumbnails.get(action.id));
      if (presetChanged || (outputJustStarted && !hasThumbnail)) {
        this.scheduleDelayedFetch(action);
      } else if (!hasThumbnail && (outputActive || !this.lastThumbnails.has(action.id))) {
        void this.fetchThumbnail(action);
      }
    }

    this.lastPresetIds.set(action.id, presetId);
    this.lastOutputActive.set(action.id, outputActive);
    this.configurePollingTimer(action, state, settings);
    await this.renderKey(action, state, showThumbnail ? this.lastThumbnails.get(action.id) : null);
  }

  private configurePollingTimer(
    action: ActionInstance<NowPlayingSettings>,
    state: ConnectionState,
    settings: NowPlayingSettings,
  ): void {
    const rawInterval = settings.refreshIntervalMs;
    const intervalMs = rawInterval === 0
      ? 0
      : Math.max(MIN_REFRESH_MS, Math.min(rawInterval ?? DEFAULT_REFRESH_MS, MAX_REFRESH_MS));

    const snap = state.snapshot;
    const outputActive = Boolean(snap && (snap.video.local.enabled || snap.video.ndi.enabled));
    const shouldPoll =
      settings.showThumbnail !== false &&
      intervalMs > 0 &&
      state.status === "connected" &&
      snap !== null &&
      outputActive &&
      !snap.playback.isPaused;

    if (!shouldPoll) {
      this.stopInterval(action.id);
      return;
    }

    if (this.timers.has(action.id) && this.timerIntervals.get(action.id) === intervalMs) {
      return;
    }

    this.stopInterval(action.id);
    const timer = setInterval(() => {
      void this.fetchThumbnail(action);
    }, intervalMs);
    this.timers.set(action.id, timer);
    this.timerIntervals.set(action.id, intervalMs);
  }

  private scheduleDelayedFetch(action: ActionInstance<NowPlayingSettings>): void {
    const existing = this.delayTimers.get(action.id);
    if (existing) {
      clearTimeout(existing);
    }
    const timer = setTimeout(() => {
      this.delayTimers.delete(action.id);
      void this.fetchThumbnail(action);
    }, PRESET_CHANGE_FETCH_DELAY_MS);
    this.delayTimers.set(action.id, timer);
  }

  private async fetchThumbnail(action: ActionInstance<NowPlayingSettings>): Promise<void> {
    if (!action.isKey() || !this.instances.has(action.id)) {
      return;
    }
    const settings = this.getSettingsFor(action.id);
    if (settings.showThumbnail === false || this.connection.state.status !== "connected") {
      return;
    }
    if (this.inFlightFetches.has(action.id)) {
      return;
    }

    this.inFlightFetches.add(action.id);
    try {
      const jpeg = await this.connection.client.fetchSnapshotJPEG(144);
      const base64 = jpeg.toString("base64");
      if (!this.instances.has(action.id)) {
        return;
      }
      this.lastThumbnails.set(action.id, base64);
      await this.renderKey(action, this.connection.state, base64);
    } catch (error) {
      if (error instanceof AcidScopeApiError && error.isNoFrame) {
        if (!this.instances.has(action.id)) {
          return;
        }
        this.lastThumbnails.set(action.id, null);
        await this.renderKey(action, this.connection.state, null);
      }
      // Transient fetch failures silently keep the last rendered card.
    } finally {
      this.inFlightFetches.delete(action.id);
    }
  }

  private async renderKey(
    action: ActionInstance<NowPlayingSettings>,
    state: ConnectionState,
    jpegBase64?: string | null,
  ): Promise<void> {
    if (!action.isKey()) {
      return;
    }
    const snap = state.snapshot;
    const connected = state.status === "connected" && snap !== null;
    const svg = renderNowPlayingSvg({
      title: connected
        ? snap.currentPreset?.title ?? "No Preset"
        : state.status === "unauthorized"
          ? "Pair PIN"
          : "AcidScope",
      subtitle: connected ? snap.currentPreset?.author ?? undefined : undefined,
      jpegBase64: connected ? jpegBase64 : null,
      isLocked: snap?.playback.isPresetLocked ?? false,
      isPaused: snap?.playback.isPaused ?? false,
      ndiEnabled: snap?.video.ndi.enabled ?? false,
      connected,
      statusLabel: !connected
        ? state.status === "unauthorized"
          ? "PAIR"
          : state.status === "connecting"
            ? "SYNC"
            : "OFFLINE"
        : undefined,
    });
    await action.setImage(svg);
  }

  private stopInterval(actionId: string): void {
    const existing = this.timers.get(actionId);
    if (existing) {
      clearInterval(existing);
      this.timers.delete(actionId);
    }
    this.timerIntervals.delete(actionId);
  }

  private stopTimers(actionId: string): void {
    this.stopInterval(actionId);
    const delay = this.delayTimers.get(actionId);
    if (delay) {
      clearTimeout(delay);
      this.delayTimers.delete(actionId);
    }
  }
}
