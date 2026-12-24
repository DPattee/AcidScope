import { action, type KeyDownEvent } from "@elgato/streamdeck";
import type { JsonObject } from "@elgato/utils";
import type { ConnectionState } from "../api/connection-manager.js";
import { ACTION_UUIDS } from "../settings.js";
import { AcidScopeAction, type ActionInstance } from "./base-action.js";

@action({ UUID: ACTION_UUIDS.playbackLock })
export class ToggleLockAction extends AcidScopeAction<JsonObject> {
  override async onKeyDown(ev: KeyDownEvent<JsonObject>): Promise<void> {
    const currentLocked = this.connection.state.snapshot?.playback.isPresetLocked ?? false;
    await this.runCommand(ev.action, async () => {
      const playback = await this.connection.client.patchPlayback({ isPresetLocked: !currentLocked });
      this.connection.applyPlayback(playback);
    });
  }

  protected override async syncInstance(
    action: ActionInstance<JsonObject>,
    state: ConnectionState,
  ): Promise<void> {
    if (!action.isKey()) {
      return;
    }
    const locked = state.snapshot?.playback.isPresetLocked ?? false;
    await action.setState(locked ? 1 : 0);
  }
}
