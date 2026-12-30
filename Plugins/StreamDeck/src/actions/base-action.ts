import streamDeck, {
  type DialAction,
  type DidReceiveSettingsEvent,
  type KeyAction,
  type PropertyInspectorDidAppearEvent,
  type PropertyInspectorDidDisappearEvent,
  type SendToPluginEvent,
  SingletonAction,
  type WillAppearEvent,
  type WillDisappearEvent,
} from "@elgato/streamdeck";
import type { JsonObject, JsonValue } from "@elgato/utils";
import type {
  ConnectionManager,
  ConnectionState,
  StateChangeReason,
} from "../api/connection-manager.js";

export type ActionInstance<T extends JsonObject> = DialAction<T> | KeyAction<T>;

export type SendToPICallback = (payload: JsonValue) => Promise<void> | void;

export interface BaseActionOptions {
  sendToPI?: SendToPICallback;
  logError?: (message: string) => void;
}

export interface PropertyInspectorCommand {
  cmd?: string;
  host?: string;
  pin?: string;
  clientName?: string;
}

export abstract class AcidScopeAction<
  TSettings extends JsonObject = JsonObject,
> extends SingletonAction<TSettings> {
  protected readonly connection: ConnectionManager;
  private readonly sendToPI: SendToPICallback;
  private readonly logError: (message: string) => void;

  protected readonly instances = new Map<string, ActionInstance<TSettings>>();
  protected readonly instanceSettings = new Map<string, TSettings>();
  private readonly activePIContexts = new Set<string>();
  private unsubscribeConnection: (() => void) | null = null;

  constructor(connection: ConnectionManager, options: BaseActionOptions = {}) {
    super();
    this.connection = connection;
    this.sendToPI = options.sendToPI ?? ((payload) => streamDeck.ui.sendToPropertyInspector(payload));
    this.logError = options.logError ?? ((msg) => streamDeck.logger.error(msg));
  }

  override async onWillAppear(ev: WillAppearEvent<TSettings>): Promise<void> {
    this.instances.set(ev.action.id, ev.action);
    this.instanceSettings.set(ev.action.id, ev.payload.settings ?? ({} as TSettings));
    this.ensureSubscribed();
    await this.syncInstance(ev.action, this.connection.state, "status");
  }

  override async onWillDisappear(ev: WillDisappearEvent<TSettings>): Promise<void> {
    this.instances.delete(ev.action.id);
    this.instanceSettings.delete(ev.action.id);
    this.maybeUnsubscribe();
  }

  override async onDidReceiveSettings(ev: DidReceiveSettingsEvent<TSettings>): Promise<void> {
    this.instances.set(ev.action.id, ev.action);
    this.instanceSettings.set(ev.action.id, ev.payload.settings ?? ({} as TSettings));
    await this.syncInstance(ev.action, this.connection.state, "settings");
  }

  override async onPropertyInspectorDidAppear(ev: PropertyInspectorDidAppearEvent<TSettings>): Promise<void> {
    if (ev?.action?.id) {
      this.activePIContexts.add(ev.action.id);
    }
    this.ensureSubscribed();
    await this.sendStatusToPI();
  }

  override async onPropertyInspectorDidDisappear(ev: PropertyInspectorDidDisappearEvent<TSettings>): Promise<void> {
    if (ev?.action?.id) {
      this.activePIContexts.delete(ev.action.id);
    }
    this.maybeUnsubscribe();
  }

  override async onSendToPlugin(ev: SendToPluginEvent<JsonValue, TSettings>): Promise<void> {
    if (ev?.action?.id) {
      this.activePIContexts.add(ev.action.id);
      this.ensureSubscribed();
    }
    const payload = ev.payload;
    if (!payload || typeof payload !== "object" || Array.isArray(payload)) {
      return;
    }
    const msg = payload as PropertyInspectorCommand;
    switch (msg.cmd) {
      case "getStatus":
        await this.sendStatusToPI();
        break;
      case "saveConnection":
        await this.handleSaveConnection(msg);
        break;
      case "testConnection":
        await this.handleTestConnection(msg);
        break;
      case "pair":
        await this.handlePair(msg);
        break;
      case "unpair":
        await this.handleUnpair();
        break;
      case "fetchLibrary":
        await this.handleFetchLibrary();
        break;
      default:
        break;
    }
  }

  protected async runCommand(
    action: ActionInstance<TSettings>,
    fn: () => Promise<void>,
  ): Promise<boolean> {
    try {
      await fn();
      return true;
    } catch (error) {
      this.logError(`Action ${this.manifestId ?? "unknown"} failed: ${error instanceof Error ? error.message : String(error)}`);
      try {
        await action.showAlert();
      } catch {
        // Ignore alert failures on disconnected actions.
      }
      return false;
    }
  }

  protected getSettingsFor(actionId: string, fallback?: TSettings): TSettings {
    return this.instanceSettings.get(actionId) ?? fallback ?? ({} as TSettings);
  }

  protected handlesReason(reason: StateChangeReason): boolean {
    return reason !== "metrics" && reason !== "playlists";
  }

  protected abstract syncInstance(
    action: ActionInstance<TSettings>,
    state: ConnectionState,
    reason: StateChangeReason,
  ): Promise<void>;

  protected async onConnectionStateChanged(
    state: ConnectionState,
    reason: StateChangeReason,
  ): Promise<void> {
    const tasks: Promise<void>[] = [];
    if (
      this.activePIContexts.size > 0 &&
      (reason === "status" || reason === "snapshot" || reason === "preset" || reason === "video" || reason === "settings")
    ) {
      tasks.push(
        this.sendStatusToPI().catch((error) => {
          this.logError(`PI status push failed: ${error instanceof Error ? error.message : String(error)}`);
        }),
      );
    }
    if (this.handlesReason(reason)) {
      for (const action of this.instances.values()) {
        tasks.push(
          this.syncInstance(action, state, reason).catch((error) => {
            this.logError(`Sync failed: ${error instanceof Error ? error.message : String(error)}`);
          }),
        );
      }
    }
    await Promise.all(tasks);
  }

  private maybeUnsubscribe(): void {
    if (this.instances.size === 0 && this.activePIContexts.size === 0 && this.unsubscribeConnection) {
      this.unsubscribeConnection();
      this.unsubscribeConnection = null;
    }
  }

  private ensureSubscribed(): void {
    if (this.unsubscribeConnection) {
      return;
    }
    this.unsubscribeConnection = this.connection.subscribe((state, reason) => {
      void this.onConnectionStateChanged(state, reason);
    });
  }

  private async sendStatusToPI(): Promise<void> {
    const s = this.connection.state;
    await this.sendToPI({
      event: "status",
      status: s.status,
      host: s.host,
      authSource: s.authSource,
      clientName: s.clientName,
      serverName: s.serverName ?? null,
      serverId: s.serverId ?? null,
      lastError: s.lastError ?? null,
      presetTitle: s.snapshot?.currentPreset?.title ?? null,
      ndiEnabled: s.snapshot?.video.ndi.enabled ?? false,
      ndiReceiverCount: s.snapshot?.video.ndi.receiverCount ?? 0,
    });
  }

  private async handleSaveConnection(msg: PropertyInspectorCommand): Promise<void> {
    try {
      await this.connection.saveConnectionSettings(msg.host ?? this.connection.host, msg.clientName);
      await this.sendStatusToPI();
      await this.sendToPI({ event: "notice", level: "success", message: "Connection settings saved." });
    } catch (error) {
      await this.sendToPI({
        event: "notice",
        level: "error",
        message: error instanceof Error ? error.message : "Invalid host URL.",
      });
    }
  }

  private async handleTestConnection(msg: PropertyInspectorCommand): Promise<void> {
    try {
      const health = await this.connection.testConnection(msg.host);
      await this.sendToPI({
        event: "notice",
        level: "success",
        message: `Reachable: ${health.serverName} (v${health.version}, API v${health.apiVersion})`,
      });
    } catch (error) {
      await this.sendToPI({
        event: "notice",
        level: "error",
        message: `Connection failed: ${error instanceof Error ? error.message : String(error)}`,
      });
    }
  }

  private async handlePair(msg: PropertyInspectorCommand): Promise<void> {
    const pin = (msg.pin ?? "").trim();
    if (!/^\d{6}$/.test(pin)) {
      await this.sendToPI({
        event: "pairResult",
        ok: false,
        message: "Enter a valid 6-digit PIN shown in AcidScope.",
      });
      return;
    }
    try {
      const result = await this.connection.pairWithPin({
        host: msg.host,
        pin,
        clientName: msg.clientName,
      });
      await this.sendStatusToPI();
      await this.sendToPI({
        event: "pairResult",
        ok: true,
        message: `Paired with ${result.serverName}.`,
      });
    } catch (error) {
      await this.sendToPI({
        event: "pairResult",
        ok: false,
        message: error instanceof Error ? error.message : "Pairing failed.",
      });
    }
  }

  private async handleUnpair(): Promise<void> {
    await this.connection.unpair();
    await this.sendStatusToPI();
    await this.sendToPI({
      event: "notice",
      level: "info",
      message: "Cleared paired token.",
    });
  }

  private async handleFetchLibrary(): Promise<void> {
    try {
      const [presetsResp, playlists, tags] = await Promise.all([
        this.connection.client.listPresets({ limit: 500 }),
        this.connection.client.listPlaylists(),
        this.connection.client.listTags(),
      ]);
      await this.sendToPI({
        event: "library",
        presets: presetsResp.items.map((p) => ({
          id: p.id,
          slug: p.slug,
          title: p.title,
          author: p.author ?? null,
          isFavorite: p.isFavorite,
        })),
        playlists: playlists.map((pl) => ({
          id: pl.id,
          slug: pl.slug,
          name: pl.name,
          count: pl.presetIds.length,
        })),
        tags: tags.map((t) => ({ tag: t.tag, count: t.count })),
      });
    } catch (error) {
      await this.sendToPI({
        event: "libraryError",
        message: error instanceof Error ? error.message : "Unable to load preset library.",
      });
    }
  }
}
