import { action, type KeyDownEvent } from "@elgato/streamdeck";
import type { JsonObject } from "@elgato/utils";
import type { ConnectionState } from "../api/connection-manager.js";
import { ACTION_UUIDS } from "../settings.js";
import { AcidScopeAction, type ActionInstance } from "./base-action.js";

@action({ UUID: ACTION_UUIDS.outputLocal })
export class ToggleLocalOutputAction extends AcidScopeAction<JsonObject> {
  override async onKeyDown(ev: KeyDownEvent<JsonObject>): Promise<void> {
    const enabled = this.connection.state.snapshot?.video.local.enabled ?? false;
    await this.runCommand(ev.action, async () => {
      const next = enabled
        ? await this.connection.client.stopVisualizer({ local: true })
        : await this.connection.client.startVisualizer({ local: true });
      this.connection.applySnapshot(next);
    });
  }

  protected override async syncInstance(
    action: ActionInstance<JsonObject>,
    state: ConnectionState,
  ): Promise<void> {
    if (!action.isKey()) {
      return;
    }
    const enabled = state.snapshot?.video.local.enabled ?? false;
    await action.setState(enabled ? 1 : 0);
  }
}
