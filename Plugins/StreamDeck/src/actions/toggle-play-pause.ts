import { action, type KeyDownEvent } from "@elgato/streamdeck";
import type { JsonObject } from "@elgato/utils";
import type { ConnectionState } from "../api/connection-manager.js";
import { ACTION_UUIDS } from "../settings.js";
import { AcidScopeAction, type ActionInstance } from "./base-action.js";

@action({ UUID: ACTION_UUIDS.playbackPause })
export class TogglePlayPauseAction extends AcidScopeAction<JsonObject> {
  override async onKeyDown(ev: KeyDownEvent<JsonObject>): Promise<void> {
    const currentPaused = this.connection.state.snapshot?.playback.isPaused ?? false;
    await this.runCommand(ev.action, async () => {
      const playback = await this.connection.client.patchPlayback({ isPaused: !currentPaused });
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
    const paused = state.snapshot?.playback.isPaused ?? false;
    await action.setState(paused ? 1 : 0);
  }
}
