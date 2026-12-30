import { action, type KeyDownEvent } from "@elgato/streamdeck";
import type { ConnectionState } from "../api/connection-manager.js";
import { ACTION_UUIDS, type RandomPresetSettings } from "../settings.js";
import { AcidScopeAction, type ActionInstance } from "./base-action.js";

@action({ UUID: ACTION_UUIDS.presetRandom })
export class RandomPresetAction extends AcidScopeAction<RandomPresetSettings> {
  override async onKeyDown(ev: KeyDownEvent<RandomPresetSettings>): Promise<void> {
    const settings = this.getSettingsFor(ev.action.id, ev.payload.settings);
    const tag = settings.tag?.trim() || undefined;
    const playlistId = settings.playlistId?.trim() || undefined;
    const transition = settings.transition === "hard" ? "hard" : "soft";

    await this.runCommand(ev.action, async () => {
      const snapshot = await this.connection.client.randomPreset({
        favoritesOnly: settings.favoritesOnly ? true : undefined,
        tag,
        playlistId,
        transition,
      });
      this.connection.applySnapshot(snapshot);
    });
  }

  protected override async syncInstance(
    _action: ActionInstance<RandomPresetSettings>,
    _state: ConnectionState,
  ): Promise<void> {
    // Stateless trigger action.
  }
}
