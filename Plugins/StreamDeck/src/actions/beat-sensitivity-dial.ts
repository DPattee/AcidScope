import {
  action,
  type DialDownEvent,
  type DialRotateEvent,
  type KeyDownEvent,
  type TouchTapEvent,
  type WillDisappearEvent,
} from "@elgato/streamdeck";
import type { ConnectionManager, ConnectionState } from "../api/connection-manager.js";
import { ACTION_UUIDS, type DialSettings } from "../settings.js";
import { clamp, formatBeatSensitivity, roundTo, toPercent } from "../utils/formatting.js";
import { renderDialStepperSvg } from "../utils/svg-renderer.js";
import { AcidScopeAction, type ActionInstance, type BaseActionOptions } from "./base-action.js";

const MIN_VALUE = 0.2;
const MAX_VALUE = 3.0;
const DEFAULT_STEP = 0.1;
const DEFAULT_VALUE = 1.0;
const FLUSH_DEBOUNCE_MS = 60;

@action({ UUID: ACTION_UUIDS.dialBeatSensitivity })
export class BeatSensitivityDialAction extends AcidScopeAction<DialSettings> {
  private optimisticValue: number | null = null;
  private pendingValue: number | null = null;
  private pendingAction: ActionInstance<DialSettings> | null = null;
  private flushTimer: ReturnType<typeof setTimeout> | null = null;
  private flushInFlight = false;
  private flushPromise: Promise<void> | null = null;
  private readonly flushDebounceMs: number;

  constructor(
    connection: ConnectionManager,
    options: BaseActionOptions & { flushDebounceMs?: number } = {},
  ) {
    super(connection, options);
    this.flushDebounceMs = options.flushDebounceMs ?? FLUSH_DEBOUNCE_MS;
  }

  override async onWillDisappear(ev: WillDisappearEvent<DialSettings>): Promise<void> {
    await super.onWillDisappear(ev);
    if (this.instances.size === 0) {
      this.cancelScheduledFlush();
      if (!this.flushInFlight) {
        this.optimisticValue = null;
      }
    }
  }

  override async onDialRotate(ev: DialRotateEvent<DialSettings>): Promise<void> {
    const settings = this.getSettingsFor(ev.action.id, ev.payload.settings);
    const step = this.resolveStep(settings);
    const current = this.currentValue();
    const next = roundTo(clamp(current + ev.payload.ticks * step, MIN_VALUE, MAX_VALUE), 2);
    this.optimisticValue = next;
    await this.renderAll();
    this.scheduleFlush(ev.action, next);
  }

  override async onDialDown(ev: DialDownEvent<DialSettings>): Promise<void> {
    this.optimisticValue = DEFAULT_VALUE;
    await this.renderAll();
    await this.enqueueImmediateFlush(ev.action, DEFAULT_VALUE);
  }

  override async onTouchTap(ev: TouchTapEvent<DialSettings>): Promise<void> {
    const settings = this.getSettingsFor(ev.action.id, ev.payload.settings);
    if (settings.touchAction === "reset") {
      this.optimisticValue = DEFAULT_VALUE;
      await this.renderAll();
      await this.enqueueImmediateFlush(ev.action, DEFAULT_VALUE);
      return;
    }

    const locked = this.connection.state.snapshot?.playback.isPresetLocked ?? false;
    await this.runCommand(ev.action, async () => {
      const playback = await this.connection.client.patchPlayback({ isPresetLocked: !locked });
      this.connection.applyPlayback(playback);
    });
  }

  override async onKeyDown(ev: KeyDownEvent<DialSettings>): Promise<void> {
    const settings = this.getSettingsFor(ev.action.id, ev.payload.settings);
    const mode = settings.keypadMode ?? "increase";
    const step = this.resolveStep(settings);
    const next = mode === "reset"
      ? DEFAULT_VALUE
      : roundTo(clamp(this.currentValue() + (mode === "decrease" ? -step : step), MIN_VALUE, MAX_VALUE), 2);

    this.optimisticValue = next;
    await this.renderAll();
    await this.enqueueImmediateFlush(ev.action, next);
  }

  protected override async syncInstance(
    action: ActionInstance<DialSettings>,
    state: ConnectionState,
  ): Promise<void> {
    const value = this.currentValue(state);
    const text = formatBeatSensitivity(value);
    const pct = toPercent(value, MIN_VALUE, MAX_VALUE);
    const locked = state.snapshot?.playback.isPresetLocked ?? false;

    if (action.isDial()) {
      await action.setFeedback({
        title: locked ? "Beat Sens [L]" : "Beat Sens",
        value: text,
        indicator: { value: pct },
      });
    } else if (action.isKey()) {
      const settings = this.getSettingsFor(action.id);
      await action.setImage(
        renderDialStepperSvg({
          label: "Beat",
          valueText: text,
          percent: pct,
          accentColor: "#F472B6",
          mode: settings.keypadMode ?? "increase",
        }),
      );
    }
  }

  private resolveStep(settings: DialSettings): number {
    const raw = Number(settings.step);
    return Number.isFinite(raw) && raw > 0 ? clamp(raw, 0.05, 1.0) : DEFAULT_STEP;
  }

  private currentValue(state: ConnectionState = this.connection.state): number {
    if (this.optimisticValue !== null) {
      return this.optimisticValue;
    }
    return state.snapshot?.playback.beatSensitivity ?? DEFAULT_VALUE;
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
    this.pendingAction = action;
    if (this.flushTimer) {
      return;
    }
    this.flushTimer = setTimeout(() => {
      this.flushTimer = null;
      void this.flushPending(this.pendingAction ?? action);
    }, this.flushDebounceMs);
  }

  private async enqueueImmediateFlush(action: ActionInstance<DialSettings>, value: number): Promise<void> {
    if (this.flushTimer) {
      clearTimeout(this.flushTimer);
      this.flushTimer = null;
    }
    this.pendingValue = value;
    this.pendingAction = action;
    await this.flushPending(action);
  }

  private cancelScheduledFlush(): void {
    this.pendingValue = null;
    this.pendingAction = null;
    if (this.flushTimer) {
      clearTimeout(this.flushTimer);
      this.flushTimer = null;
    }
  }

  private async flushPending(action: ActionInstance<DialSettings>): Promise<void> {
    if (this.flushInFlight) {
      await this.flushPromise;
      if (this.pendingValue !== null && !this.flushInFlight) {
        await this.flushPending(this.pendingAction ?? action);
      }
      return;
    }
    if (this.pendingValue === null) {
      return;
    }
    this.flushInFlight = true;
    const run = (async () => {
      try {
        while (this.pendingValue !== null) {
          const valueToSend = this.pendingValue;
          const targetAction = this.pendingAction ?? action;
          this.pendingValue = null;
          this.pendingAction = null;
          const ok = await this.runCommand(targetAction, async () => {
            const playback = await this.connection.client.patchPlayback({ beatSensitivity: valueToSend });
            if (this.pendingValue === null) {
              this.optimisticValue = null;
            }
            this.connection.applyPlayback(playback);
          });
          if (!ok && this.pendingValue === null) {
            this.optimisticValue = null;
            await this.renderAll();
          }
        }
      } finally {
        this.flushInFlight = false;
        this.flushPromise = null;
      }
    })();
    this.flushPromise = run;
    await run;
  }
}
