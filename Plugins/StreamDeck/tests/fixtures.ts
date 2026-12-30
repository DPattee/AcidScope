import type { AppStateSnapshot } from "../src/api/types.js";

export function makeSnapshot(overrides: Partial<AppStateSnapshot> = {}): AppStateSnapshot {
  return {
    serverId: "server-123",
    serverName: "Studio Mac — AcidScope",
    updatedAt: "2026-12-24T12:00:00Z",
    playback: {
      isPaused: false,
      isPresetLocked: false,
      isShuffled: false,
      presetDurationSec: 30,
      softCutDurationSec: 3,
      beatSensitivity: 1.0,
      hardCutEnabled: false,
      hardCutSensitivity: 2.0,
      hardCutDurationSec: 20,
      meshWidth: 48,
      meshHeight: 36,
      ...(overrides.playback ?? {}),
    },
    currentPreset:
      overrides.currentPreset !== undefined
        ? overrides.currentPreset
        : {
            id: "preset-abc123",
            slug: "acid-plasma-vortex",
            title: "Acid Plasma Vortex",
            author: "AcidScope",
            folder: "Starter",
            fileName: "AcidScope - Acid Plasma Vortex.milk",
            isFavorite: true,
            isQuarantined: false,
            quarantineReason: null,
            tags: ["plasma", "retro"],
          },
    historyIndex: overrides.historyIndex ?? 0,
    presetCount: overrides.presetCount ?? 15,
    activePlaylistId: overrides.activePlaylistId ?? null,
    activePlaylistSlug: overrides.activePlaylistSlug ?? null,
    activePlaylistName: overrides.activePlaylistName ?? null,
    audio: overrides.audio ?? {
      activeSource: {
        type: "systemTap",
        identifier: null,
        displayName: "System Audio",
        channelOffset: 0,
        sampleRate: 48000,
        channels: 2,
        ndiConnectionState: null,
      },
      settings: {
        gainDb: 0,
        agcEnabled: true,
        isMuted: false,
        bassSensitivity: 1.0,
        midSensitivity: 1.0,
        trebleSensitivity: 1.0,
      },
      systemTapAvailable: true,
      permissionStatus: "granted",
      isSilent: false,
    },
    video: overrides.video ?? {
      local: {
        enabled: true,
        mode: "windowed",
        displayId: null,
        hudMode: "auto",
        fps: 60,
      },
      ndi: {
        enabled: false,
        streamName: "AcidScope",
        groups: null,
        width: 1920,
        height: 1080,
        fps: 60,
        pixelFormat: "uyvy",
        includeAudio: false,
        hudBurnIn: false,
        pauseWhenNoReceivers: true,
        receiverCount: 0,
      },
    },
    metrics: overrides.metrics ?? {
      renderFps: 60,
      gpuFrameMs: 4.1,
      ndiReceiverCount: 0,
      droppedFrames: 0,
    },
  };
}
