import { action, type KeyDownEvent } from "@elgato/streamdeck";
import type { ConnectionState } from "../api/connection-manager.js";
import { ACTION_UUIDS, type PresetStepSettings } from "../settings.js";
import { AcidScopeAction, type ActionInstance } from "./base-action.js";

@action({ UUID: ACTION_UUIDS.presetPrev })
export class PrevPresetAction extends AcidScopeAction<PresetStepSettings> {
  override async onKeyDown(ev: KeyDownEvent<PresetStepSettings>): Promise<void> {
    const settings = this.getSettingsFor(ev.action.id, ev.payload.settings);
    const transition = settings.transition === "hard" ? "hard" : "soft";
    await this.runCommand(ev.action, async () => {
      const snapshot = await this.connection.client.previousPreset(transition);
      this.connection.applySnapshot(snapshot);
    });
  }

  protected override async syncInstance(
    _action: ActionInstance<PresetStepSettings>,
    _state: ConnectionState,
  ): Promise<void> {
    // Stateless trigger action.
  }
}
