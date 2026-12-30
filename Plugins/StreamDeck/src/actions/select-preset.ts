import { action, type KeyDownEvent } from "@elgato/streamdeck";
import type { ConnectionState } from "../api/connection-manager.js";
import { ACTION_UUIDS, type SelectPresetSettings } from "../settings.js";
import { wrapKeyTitle } from "../utils/formatting.js";
import { AcidScopeAction, type ActionInstance } from "./base-action.js";

@action({ UUID: ACTION_UUIDS.presetSelect })
export class SelectPresetAction extends AcidScopeAction<SelectPresetSettings> {
  override async onKeyDown(ev: KeyDownEvent<SelectPresetSettings>): Promise<void> {
    const settings = this.getSettingsFor(ev.action.id, ev.payload.settings);
    const presetId = settings.presetId?.trim();
    if (!presetId) {
      await ev.action.showAlert();
      return;
    }
    const transition = settings.transition === "hard" ? "hard" : "soft";
    await this.runCommand(ev.action, async () => {
      const snapshot = await this.connection.client.selectPreset({ presetId, transition });
      this.connection.applySnapshot(snapshot);
    });
  }

  protected override async syncInstance(
    action: ActionInstance<SelectPresetSettings>,
    state: ConnectionState,
  ): Promise<void> {
    if (!action.isKey()) {
      return;
    }
    const settings = this.getSettingsFor(action.id);
    const target = settings.presetId?.trim();
    const current = state.snapshot?.currentPreset;
    const isActive = Boolean(target && current && (current.id === target || current.slug === target));
    await action.setState(isActive ? 1 : 0);

    if (settings.showTitle !== false && (settings.presetTitle || target)) {
      await action.setTitle(wrapKeyTitle(settings.presetTitle || target || "", 10, 2));
    } else {
      await action.setTitle("");
    }
  }
}
