import { action, type KeyDownEvent } from "@elgato/streamdeck";
import type { JsonObject } from "@elgato/utils";
import type { ConnectionState } from "../api/connection-manager.js";
import { ACTION_UUIDS } from "../settings.js";
import { AcidScopeAction, type ActionInstance } from "./base-action.js";

@action({ UUID: ACTION_UUIDS.audioMute })
export class ToggleMuteAction extends AcidScopeAction<JsonObject> {
  override async onKeyDown(ev: KeyDownEvent<JsonObject>): Promise<void> {
    const currentMuted = this.connection.state.snapshot?.audio.settings.isMuted ?? false;
    await this.runCommand(ev.action, async () => {
      const audio = await this.connection.client.setAudioMuted(!currentMuted);
      this.connection.applyAudio(audio);
    });
  }

  protected override async syncInstance(
    action: ActionInstance<JsonObject>,
    state: ConnectionState,
  ): Promise<void> {
    if (!action.isKey()) {
      return;
    }
    const muted = state.snapshot?.audio.settings.isMuted ?? false;
    await action.setState(muted ? 1 : 0);
  }
}
