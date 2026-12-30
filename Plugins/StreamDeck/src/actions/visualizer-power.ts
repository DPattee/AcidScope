import { action, type KeyDownEvent } from "@elgato/streamdeck";
import type { ConnectionState } from "../api/connection-manager.js";
import { ACTION_UUIDS, type VisualizerPowerSettings } from "../settings.js";
import { AcidScopeAction, type ActionInstance } from "./base-action.js";

@action({ UUID: ACTION_UUIDS.visualizerPower })
export class VisualizerPowerAction extends AcidScopeAction<VisualizerPowerSettings> {
  override async onKeyDown(ev: KeyDownEvent<VisualizerPowerSettings>): Promise<void> {
    const snap = this.connection.state.snapshot;
    const isRunning = Boolean(snap && (snap.video.local.enabled || snap.video.ndi.enabled));

    if (isRunning) {
      await this.runCommand(ev.action, async () => {
        const next = await this.connection.client.stopVisualizer({});
        this.connection.applySnapshot(next);
      });
      return;
    }

    const settings = this.getSettingsFor(ev.action.id, ev.payload.settings);
    const startLocal = settings.startLocal ?? true;
    const startNdi = settings.startNdi ?? false;
    const payload =
      !startLocal && !startNdi
        ? { local: true }
        : { local: startLocal, ndi: startNdi };

    await this.runCommand(ev.action, async () => {
      const next = await this.connection.client.startVisualizer(payload);
      this.connection.applySnapshot(next);
    });
  }

  protected override async syncInstance(
    action: ActionInstance<VisualizerPowerSettings>,
    state: ConnectionState,
  ): Promise<void> {
    if (!action.isKey()) {
      return;
    }
    const snap = state.snapshot;
    const isRunning = Boolean(snap && (snap.video.local.enabled || snap.video.ndi.enabled));
    await action.setState(isRunning ? 1 : 0);
  }
}
