import streamDeck from "@elgato/streamdeck";
import { BeatSensitivityDialAction } from "./actions/beat-sensitivity-dial.js";
import { NextPresetAction } from "./actions/next-preset.js";
import { NowPlayingAction } from "./actions/now-playing.js";
import { PresetDurationDialAction } from "./actions/preset-duration-dial.js";
import { PrevPresetAction } from "./actions/prev-preset.js";
import { RandomPresetAction } from "./actions/random-preset.js";
import { SelectPresetAction } from "./actions/select-preset.js";
import { ToggleLocalOutputAction } from "./actions/toggle-local-output.js";
import { ToggleLockAction } from "./actions/toggle-lock.js";
import { ToggleMuteAction } from "./actions/toggle-mute.js";
import { ToggleNdiOutputAction } from "./actions/toggle-ndi-output.js";
import { TogglePlayPauseAction } from "./actions/toggle-play-pause.js";
import { VisualizerPowerAction } from "./actions/visualizer-power.js";
import { ConnectionManager } from "./api/connection-manager.js";
import type { GlobalSettings } from "./settings.js";

streamDeck.logger.setLevel("info");

const connection = new ConnectionManager({
  saveGlobalSettings: (settings) => streamDeck.settings.setGlobalSettings(settings),
  logger: {
    debug: (msg) => streamDeck.logger.debug(msg),
    info: (msg) => streamDeck.logger.info(msg),
    warn: (msg) => streamDeck.logger.warn(msg),
    error: (msg) => streamDeck.logger.error(msg),
  },
});

// Register all 13 AcidScope actions.
streamDeck.actions.registerAction(new NextPresetAction(connection));
streamDeck.actions.registerAction(new PrevPresetAction(connection));
streamDeck.actions.registerAction(new RandomPresetAction(connection));
streamDeck.actions.registerAction(new SelectPresetAction(connection));
streamDeck.actions.registerAction(new NowPlayingAction(connection));
streamDeck.actions.registerAction(new ToggleLockAction(connection));
streamDeck.actions.registerAction(new TogglePlayPauseAction(connection));
streamDeck.actions.registerAction(new ToggleMuteAction(connection));
streamDeck.actions.registerAction(new VisualizerPowerAction(connection));
streamDeck.actions.registerAction(new ToggleLocalOutputAction(connection));
streamDeck.actions.registerAction(new ToggleNdiOutputAction(connection));
streamDeck.actions.registerAction(new BeatSensitivityDialAction(connection));
streamDeck.actions.registerAction(new PresetDurationDialAction(connection));

// Re-sync connection whenever global settings are updated externally.
streamDeck.settings.onDidReceiveGlobalSettings<GlobalSettings>((ev) => {
  void connection.applyGlobalSettings(ev.settings ?? {});
});

// Connect to Stream Deck, then load global settings and open the AcidScope WebSocket.
await streamDeck.connect();
const initialGlobalSettings = await streamDeck.settings.getGlobalSettings<GlobalSettings>();
await connection.initialize(initialGlobalSettings ?? {});
