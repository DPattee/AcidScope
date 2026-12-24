import {
  action,
  type DialDownEvent,
  type DialRotateEvent,
  type KeyDownEvent,
  type TouchTapEvent,
} from "@elgato/streamdeck";
import type { ConnectionManager, ConnectionState } from "../api/connection-manager.js";
import { ACTION_UUIDS, type DialSettings } from "../settings.js";
import { clamp, formatPresetDuration, toPercent } from "../utils/formatting.js";
import { renderDialStepperSvg } from "../utils/svg-renderer.js";
import { AcidScopeAction, type ActionInstance, type BaseActionOptions } from "./base-action.js";

const MIN_DURATION = 5;
const MAX_DURATION = 120;
const DEFAULT_STEP = 5;
const DEFAULT_DURATION = 30;
const FLUSH_DEBOUNCE_MS = 60;

@action({ UUID: ACTION_UUIDS.dialPresetDuration })
export class PresetDurationDialAction extends AcidScopeAction<DialSettings> {
  private optimisticValue: number | null = null;
  private pendingValue: number | null = null;
  private flushTimer: ReturnType<typeof setTimeout> | null = null;
  private flushInFlight = false;
  private readonly flushDebounceMs: number;

  constructor(
    connection: ConnectionManager,
    options: BaseActionOptions & { flushDebounceMs?: number } = {},
  ) {
    super(connection, options);
    this.flushDebounceMs = options.flushDebounceMs ?? FLUSH_DEBOUNCE_MS;
  }

  override async onDialRotate(ev: DialRotateEvent<DialSettings>): Promise<void> {
    const settings = this.getSettingsFor(ev.action.id, ev.payload.settings);
    const step = this.resolveStep(settings);
    const next = Math.round(clamp(this.currentValue() + ev.payload.ticks * step, MIN_DURATION, MAX_DURATION));
    this.optimisticValue = next;
    await this.renderAll();
    this.scheduleFlush(ev.action, next);
  }

  override async onDialDown(ev: DialDownEvent<DialSettings>): Promise<void> {
    const locked = this.connection.state.snapshot?.playback.isPresetLocked ?? false;
    await this.runCommand(ev.action, async () => {
      const playback = await this.connection.client.patchPlayback({ isPresetLocked: !locked });
      this.connection.applyPlayback(playback);
    });
  }

  override async onTouchTap(ev: TouchTapEvent<DialSettings>): Promise<void> {
    this.optimisticValue = DEFAULT_DURATION;
    this.cancelScheduledFlush();
    await this.renderAll();
    await this.runCommand(ev.action, async () => {
      const playback = await this.connection.client.patchPlayback({ presetDurationSec: DEFAULT_DURATION });
      this.optimisticValue = null;
      this.connection.applyPlayback(playback);
    });
  }

  override async onKeyDown(ev: KeyDownEvent<DialSettings>): Promise<void> {
    const settings = this.getSettingsFor(ev.action.id, ev.payload.settings);
    const mode = settings.keypadMode ?? "increase";
    const step = this.resolveStep(settings);
    const next = mode === "reset"
      ? DEFAULT_DURATION
      : Math.round(clamp(this.currentValue() + (mode === "decrease" ? -step : step), MIN_DURATION, MAX_DURATION));

    this.optimisticValue = next;
    await this.renderAll();
    await this.runCommand(ev.action, async () => {
      const playback = await this.connection.client.patchPlayback({ presetDurationSec: next });
      this.optimisticValue = null;
      this.connection.applyPlayback(playback);
    });
  }

  protected override async syncInstance(
    action: ActionInstance<DialSettings>,
    state: ConnectionState,
  ): Promise<void> {
    const value = this.currentValue(state);
    const text = formatPresetDuration(value);
    const pct = toPercent(value, MIN_DURATION, MAX_DURATION);
    const locked = state.snapshot?.playback.isPresetLocked ?? false;

    if (action.isDial()) {
      await action.setFeedback({
        title: locked ? "Duration [LOCK]" : "Duration",
        value: text,
        indicator: { value: pct },
      });
    } else if (action.isKey()) {
      const settings = this.getSettingsFor(action.id);
      await action.setImage(
        renderDialStepperSvg({
          label: "Duration",
          valueText: text,
          percent: pct,
          accentColor: "#18DCE2",
          mode: settings.keypadMode ?? "increase",
        }),
      );
    }
  }

  private resolveStep(settings: DialSettings): number {
    const raw = Number(settings.step);
    return Number.isFinite(raw) && raw > 0 ? clamp(raw, 1, 60) : DEFAULT_STEP;
  }

  private currentValue(state: ConnectionState = this.connection.state): number {
    if (this.optimisticValue !== null) {
      return this.optimisticValue;
    }
    return state.snapshot?.playback.presetDurationSec ?? DEFAULT_DURATION;
  }

  private async renderAll(): Promise<void> {
    const state = this.connection.state;
    const tasks: Promise<void>[] = [];
    for (const instance of this.instances.values()) {
      tasks.push(this.syncInstance(instance, state));
    }
    await Promise.all(tasks);
  }

  private scheduleFlush(action: ActionInstance<DialSettings>, value: number): void {
    this.pendingValue = value;
    if (this.flushTimer) {
      return;
    }
    this.flushTimer = setTimeout(() => {
      this.flushTimer = null;
      void this.flushPending(action);
    }, this.flushDebounceMs);
  }

  private cancelScheduledFlush(): void {
    this.pendingValue = null;
    if (this.flushTimer) {
      clearTimeout(this.flushTimer);
      this.flushTimer = null;
    }
  }

  private async flushPending(action: ActionInstance<DialSettings>): Promise<void> {
    if (this.flushInFlight || this.pendingValue === null) {
      return;
    }
    const valueToSend = this.pendingValue;
    this.pendingValue = null;
    this.flushInFlight = true;
    try {
      const ok = await this.runCommand(action, async () => {
        const playback = await this.connection.client.patchPlayback({ presetDurationSec: valueToSend });
        if (this.pendingValue === null) {
          this.optimisticValue = null;
        }
        this.connection.applyPlayback(playback);
      });
      if (!ok && this.pendingValue === null) {
        this.optimisticValue = null;
        await this.renderAll();
      }
    } finally {
      this.flushInFlight = false;
      if (this.pendingValue !== null) {
        void this.flushPending(action);
      }
    }
  }
}
