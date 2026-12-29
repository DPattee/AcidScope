import { action, type KeyDownEvent } from "@elgato/streamdeck";
import type { JsonObject } from "@elgato/utils";
import type { ConnectionState, StateChangeReason } from "../api/connection-manager.js";
import { ACTION_UUIDS } from "../settings.js";
import { renderNdiBadgeSvg } from "../utils/svg-renderer.js";
import { AcidScopeAction, type ActionInstance } from "./base-action.js";

@action({ UUID: ACTION_UUIDS.outputNdi })
export class ToggleNdiOutputAction extends AcidScopeAction<JsonObject> {
  override async onKeyDown(ev: KeyDownEvent<JsonObject>): Promise<void> {
    const enabled = this.connection.state.snapshot?.video.ndi.enabled ?? false;
    await this.runCommand(ev.action, async () => {
      const next = enabled
        ? await this.connection.client.stopVisualizer({ ndi: true })
        : await this.connection.client.startVisualizer({ ndi: true });
      this.connection.applySnapshot(next);
    });
  }

  protected override handlesReason(reason: StateChangeReason): boolean {
    return (
      reason === "status" ||
      reason === "snapshot" ||
      reason === "video" ||
      reason === "metrics" ||
      reason === "settings"
    );
  }

  protected override async syncInstance(
    action: ActionInstance<JsonObject>,
    state: ConnectionState,
  ): Promise<void> {
    if (!action.isKey()) {
      return;
    }
    const snap = state.snapshot;
    const connected = state.status === "connected" && snap !== null;
    const enabled = snap?.video.ndi.enabled ?? false;
    const receiverCount = snap?.video.ndi.receiverCount ?? snap?.metrics.ndiReceiverCount ?? 0;

    await action.setState(enabled ? 1 : 0);
    await action.setImage(
      renderNdiBadgeSvg({
        enabled,
        receiverCount,
        connected,
      }),
    );
  }
}
