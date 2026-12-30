import { readFileSync } from "node:fs";
import path from "node:path";
import type { JsonObject } from "@elgato/utils";
import { afterEach, describe, expect, it, vi } from "vitest";
import { BeatSensitivityDialAction } from "../src/actions/beat-sensitivity-dial.js";
import { NextPresetAction } from "../src/actions/next-preset.js";
import { NowPlayingAction } from "../src/actions/now-playing.js";
import { PresetDurationDialAction } from "../src/actions/preset-duration-dial.js";
import { PrevPresetAction } from "../src/actions/prev-preset.js";
import { RandomPresetAction } from "../src/actions/random-preset.js";
import { SelectPresetAction } from "../src/actions/select-preset.js";
import { ToggleLocalOutputAction } from "../src/actions/toggle-local-output.js";
import { ToggleLockAction } from "../src/actions/toggle-lock.js";
import { ToggleMuteAction } from "../src/actions/toggle-mute.js";
import { ToggleNdiOutputAction } from "../src/actions/toggle-ndi-output.js";
import { TogglePlayPauseAction } from "../src/actions/toggle-play-pause.js";
import { VisualizerPowerAction } from "../src/actions/visualizer-power.js";
import { ConnectionManager } from "../src/api/connection-manager.js";
import { AcidScopeApiError } from "../src/api/rest-client.js";
import type { AppStateSnapshot } from "../src/api/types.js";
import { makeSnapshot } from "./fixtures.js";

function createMockAction(id: string, kind: "key" | "dial" = "key") {
  const states: number[] = [];
  const titles: Array<string | undefined> = [];
  const images: Array<string | undefined> = [];
  const feedbacks: unknown[] = [];
  const alerts: number[] = [];

  const mock = {
    id,
    manifestId: "mock",
    device: { id: "dev-1" },
    isKey: () => kind === "key",
    isDial: () => kind === "dial",
    setState: vi.fn(async (s: number) => {
      states.push(s);
    }),
    setTitle: vi.fn(async (t?: string) => {
      titles.push(t);
    }),
    setImage: vi.fn(async (img?: string) => {
      images.push(img);
    }),
    setFeedback: vi.fn(async (fb: unknown) => {
      feedbacks.push(fb);
    }),
    showAlert: vi.fn(async () => {
      alerts.push(1);
    }),
    getSettings: vi.fn(async () => ({})),
    setSettings: vi.fn(async () => {}),
    _states: states,
    _titles: titles,
    _images: images,
    _feedbacks: feedbacks,
    _alerts: alerts,
  };

  return mock as unknown as Record<string, any> & {
    _states: number[];
    _titles: Array<string | undefined>;
    _images: Array<string | undefined>;
    _feedbacks: unknown[];
    _alerts: number[];
  };
}

function makeFakeConnection(initial: AppStateSnapshot) {
  const manager = new ConnectionManager({
    saveGlobalSettings: async () => {},
    readLocalTokenFn: async () => "test-token",
  });
  // Seed connected state with snapshot.
  (manager as unknown as { status: string; snapshot: AppStateSnapshot }).status = "connected";
  (manager as unknown as { snapshot: AppStateSnapshot }).snapshot = initial;
  return manager;
}

describe("AcidScope Stream Deck Actions", () => {
  afterEach(() => {
    vi.useRealTimers();
    vi.restoreAllMocks();
  });

  it("preset next / prev / random / select call matching REST endpoints and update active state", async () => {
    const conn = makeFakeConnection(makeSnapshot());
    const nextSpy = vi.spyOn(conn.client, "nextPreset").mockResolvedValue(makeSnapshot());
    const prevSpy = vi.spyOn(conn.client, "previousPreset").mockResolvedValue(makeSnapshot());
    const randomSpy = vi.spyOn(conn.client, "randomPreset").mockResolvedValue(makeSnapshot());
    const selectSpy = vi.spyOn(conn.client, "selectPreset").mockResolvedValue(makeSnapshot());

    const nextAction = new NextPresetAction(conn, { sendToPI: () => {}, logError: () => {} });
    const nextKey = createMockAction("k-next");
    await nextAction.onWillAppear({ action: nextKey, payload: { settings: { transition: "hard" } } } as any);
    await nextAction.onKeyDown({ action: nextKey, payload: { settings: { transition: "hard" } } } as any);
    expect(nextSpy).toHaveBeenCalledWith("hard");

    const prevAction = new PrevPresetAction(conn, { sendToPI: () => {}, logError: () => {} });
    const prevKey = createMockAction("k-prev");
    await prevAction.onKeyDown({ action: prevKey, payload: { settings: { transition: "soft" } } } as any);
    expect(prevSpy).toHaveBeenCalledWith("soft");

    const randomAction = new RandomPresetAction(conn, { sendToPI: () => {}, logError: () => {} });
    const randomKey = createMockAction("k-rand");
    await randomAction.onKeyDown({
      action: randomKey,
      payload: { settings: { favoritesOnly: true, tag: "retro", playlistId: "pl-1", transition: "hard" } },
    } as any);
    expect(randomSpy).toHaveBeenCalledWith({
      favoritesOnly: true,
      tag: "retro",
      playlistId: "pl-1",
      transition: "hard",
    });

    const selectAction = new SelectPresetAction(conn, { sendToPI: () => {}, logError: () => {} });
    const selectKey = createMockAction("k-sel");
    await selectAction.onWillAppear({
      action: selectKey,
      payload: { settings: { presetId: "acid-plasma-vortex", presetTitle: "Acid Plasma Vortex", transition: "soft" } },
    } as any);
    expect(selectKey._states.at(-1)).toBe(1);
    await selectAction.onKeyDown({
      action: selectKey,
      payload: { settings: { presetId: "acid-plasma-vortex", transition: "soft" } },
    } as any);
    expect(selectSpy).toHaveBeenCalledWith({ presetId: "acid-plasma-vortex", transition: "soft" });
  });

  it("toggle lock, pause, and mute reflect state and flip on key press", async () => {
    const conn = makeFakeConnection(makeSnapshot());
    const patchSpy = vi.spyOn(conn.client, "patchPlayback").mockImplementation(async (patch) => ({
      ...conn.state.snapshot!.playback,
      ...patch,
    }));
    const muteSpy = vi.spyOn(conn.client, "setAudioMuted").mockImplementation(async (isMuted) => {
      const audio = structuredClone(conn.state.snapshot!.audio);
      audio.settings.isMuted = isMuted;
      return audio;
    });

    const lockAct = new ToggleLockAction(conn, { sendToPI: () => {}, logError: () => {} });
    const lockKey = createMockAction("k-lock");
    await lockAct.onWillAppear({ action: lockKey, payload: { settings: {} as JsonObject } } as any);
    expect(lockKey._states.at(-1)).toBe(0);
    await lockAct.onKeyDown({ action: lockKey, payload: { settings: {} as JsonObject } } as any);
    expect(patchSpy).toHaveBeenCalledWith({ isPresetLocked: true });
    expect(lockKey._states.at(-1)).toBe(1);

    const pauseAct = new TogglePlayPauseAction(conn, { sendToPI: () => {}, logError: () => {} });
    const pauseKey = createMockAction("k-pause");
    await pauseAct.onWillAppear({ action: pauseKey, payload: { settings: {} as JsonObject } } as any);
    await pauseAct.onKeyDown({ action: pauseKey, payload: { settings: {} as JsonObject } } as any);
    expect(patchSpy).toHaveBeenCalledWith({ isPaused: true });
    expect(pauseKey._states.at(-1)).toBe(1);

    const muteAct = new ToggleMuteAction(conn, { sendToPI: () => {}, logError: () => {} });
    const muteKey = createMockAction("k-mute");
    await muteAct.onWillAppear({ action: muteKey, payload: { settings: {} as JsonObject } } as any);
    await muteAct.onKeyDown({ action: muteKey, payload: { settings: {} as JsonObject } } as any);
    expect(muteSpy).toHaveBeenCalledWith(true);
    expect(muteKey._states.at(-1)).toBe(1);
  });

  it("output toggles handle visualizer power, local display, and NDI badge receiver counts", async () => {
    const initial = makeSnapshot();
    initial.video.local.enabled = false;
    initial.video.ndi.enabled = false;
    initial.video.ndi.receiverCount = 0;
    const conn = makeFakeConnection(initial);

    const startSpy = vi.spyOn(conn.client, "startVisualizer").mockImplementation(async (req) => {
      const next = structuredClone(conn.state.snapshot!);
      if (req?.local) next.video.local.enabled = true;
      if (req?.ndi) next.video.ndi.enabled = true;
      return next;
    });
    const stopSpy = vi.spyOn(conn.client, "stopVisualizer").mockImplementation(async (req) => {
      const next = structuredClone(conn.state.snapshot!);
      if (req?.local === undefined && req?.ndi === undefined) {
        next.video.local.enabled = false;
        next.video.ndi.enabled = false;
      } else {
        if (req.local) next.video.local.enabled = false;
        if (req.ndi) next.video.ndi.enabled = false;
      }
      return next;
    });

    const powerAct = new VisualizerPowerAction(conn, { sendToPI: () => {}, logError: () => {} });
    const powerKey = createMockAction("k-power");
    await powerAct.onWillAppear({ action: powerKey, payload: { settings: { startLocal: true, startNdi: true } } } as any);
    expect(powerKey._states.at(-1)).toBe(0);
    await powerAct.onKeyDown({ action: powerKey, payload: { settings: { startLocal: true, startNdi: true } } } as any);
    expect(startSpy).toHaveBeenCalledWith({ local: true, ndi: true });
    expect(powerKey._states.at(-1)).toBe(1);

    const localAct = new ToggleLocalOutputAction(conn, { sendToPI: () => {}, logError: () => {} });
    const localKey = createMockAction("k-local");
    await localAct.onWillAppear({ action: localKey, payload: { settings: {} } } as any);
    expect(localKey._states.at(-1)).toBe(1);
    await localAct.onKeyDown({ action: localKey, payload: { settings: {} } } as any);
    expect(stopSpy).toHaveBeenCalledWith({ local: true });
    expect(localKey._states.at(-1)).toBe(0);

    const ndiAct = new ToggleNdiOutputAction(conn, { sendToPI: () => {}, logError: () => {} });
    const ndiKey = createMockAction("k-ndi");
    await ndiAct.onWillAppear({ action: ndiKey, payload: { settings: {} } } as any);
    expect(ndiKey._states.at(-1)).toBe(1);
    expect(decodeURIComponent(ndiKey._images.at(-1) ?? "")).toContain("0 RX");

    const updated = structuredClone(conn.state.snapshot!);
    updated.video.ndi.receiverCount = 4;
    conn.applySnapshot(updated);
    await new Promise((r) => setTimeout(r, 10));
    expect(decodeURIComponent(ndiKey._images.at(-1) ?? "")).toContain("4 RX");
  });

  it("now-playing renders snapshot thumbnail, handles 503 gracefully, and cleans up timers", async () => {
    vi.useFakeTimers();
    const conn = makeFakeConnection(makeSnapshot());
    const fakeJpeg = Buffer.from([0xff, 0xd8, 0xff, 0xd9]);
    const snapSpy = vi.spyOn(conn.client, "fetchSnapshotJPEG").mockResolvedValue(fakeJpeg);

    const nowAct = new NowPlayingAction(conn, { sendToPI: () => {}, logError: () => {} });
    const key = createMockAction("k-now");
    await nowAct.onWillAppear({
      action: key,
      payload: { settings: { showThumbnail: true, refreshIntervalMs: 1000, pressAction: "refresh" } },
    } as any);

    await vi.advanceTimersByTimeAsync(10);
    expect(snapSpy).toHaveBeenCalledTimes(1);
    expect(decodeURIComponent(key._images.at(-1) ?? "")).toContain("data:image/jpeg;base64,");
    expect(decodeURIComponent(key._images.at(-1) ?? "")).toContain("Acid Plasma");

    // 503 should clear image cleanly without crashing or alerting.
    snapSpy.mockRejectedValueOnce(new AcidScopeApiError(503, "No frame"));
    await vi.advanceTimersByTimeAsync(1000);
    expect(key._alerts).toHaveLength(0);
    expect(decodeURIComponent(key._images.at(-1) ?? "")).not.toContain("data:image/jpeg;base64,");

    // Disappearing stops polling timers.
    const callsBeforeDisappear = snapSpy.mock.calls.length;
    await nowAct.onWillDisappear({ action: key, payload: { settings: {} } } as any);
    await vi.advanceTimersByTimeAsync(5000);
    expect(snapSpy.mock.calls.length).toBe(callsBeforeDisappear);
  });

  it("beat sensitivity & preset duration dials coalesce rapid rotations and support keypad steppers", async () => {
    vi.useFakeTimers();
    const conn = makeFakeConnection(makeSnapshot());
    const patchSpy = vi.spyOn(conn.client, "patchPlayback").mockImplementation(async (patch) => ({
      ...conn.state.snapshot!.playback,
      ...patch,
    }));

    const beatAct = new BeatSensitivityDialAction(conn, {
      sendToPI: () => {},
      logError: () => {},
      flushDebounceMs: 50,
    });
    const beatDial = createMockAction("d-beat", "dial");
    await beatAct.onWillAppear({ action: beatDial, payload: { settings: { step: 0.2 } } } as any);

    await beatAct.onDialRotate({ action: beatDial, payload: { ticks: 2, settings: { step: 0.2 } } } as any);
    await beatAct.onDialRotate({ action: beatDial, payload: { ticks: 3, settings: { step: 0.2 } } } as any);
    // Immediate optimistic feedback reflects 1.0 + 0.4 + 0.6 = 2.0x before debounce flushes.
    expect(beatDial._feedbacks.at(-1)).toMatchObject({ title: "Beat Sens", value: "2.0x" });
    expect(patchSpy).not.toHaveBeenCalled();

    await vi.advanceTimersByTimeAsync(60);
    expect(patchSpy).toHaveBeenCalledTimes(1);
    expect(patchSpy).toHaveBeenCalledWith({ beatSensitivity: 2 });

    // Keypad stepper mode on preset duration dial.
    const durAct = new PresetDurationDialAction(conn, {
      sendToPI: () => {},
      logError: () => {},
      flushDebounceMs: 50,
    });
    const durKey = createMockAction("k-dur", "key");
    await durAct.onWillAppear({
      action: durKey,
      payload: { settings: { step: 10, keypadMode: "increase" } },
    } as any);
    await durAct.onKeyDown({
      action: durKey,
      payload: { settings: { step: 10, keypadMode: "increase" } },
    } as any);
    expect(patchSpy).toHaveBeenLastCalledWith({ presetDurationSec: 40 });
    expect(decodeURIComponent(durKey._images.at(-1) ?? "")).toContain("40s");
  });

  it("now-playing polling is not starved by 1 Hz metrics, handles multi-instance & toggle, and guards 503 after disappear", async () => {
    vi.useFakeTimers();
    const conn = makeFakeConnection(makeSnapshot());
    const fakeJpeg = Buffer.from([0xff, 0xd8, 0xff, 0xd9]);
    let resolveDeferred503: (() => void) | null = null;
    const snapSpy = vi.spyOn(conn.client, "fetchSnapshotJPEG").mockResolvedValue(fakeJpeg);

    const nowAct = new NowPlayingAction(conn, { sendToPI: () => {}, logError: () => {} });
    const keyA = createMockAction("k-now-a");
    const keyB = createMockAction("k-now-b");

    await nowAct.onWillAppear({
      action: keyA,
      payload: { settings: { showThumbnail: true, refreshIntervalMs: 2000 } },
    } as any);
    await nowAct.onWillAppear({
      action: keyB,
      payload: { settings: { showThumbnail: true, refreshIntervalMs: 2000 } },
    } as any);
    await vi.advanceTimersByTimeAsync(10);
    expect(snapSpy).toHaveBeenCalledTimes(2);

    // Simulate 1 Hz metrics.updated events; the 2000ms polling timer must still fire.
    const emitMetrics = () => {
      (conn as unknown as { notify: (reason: string) => void }).notify("metrics");
    };
    await vi.advanceTimersByTimeAsync(1000);
    emitMetrics();
    await vi.advanceTimersByTimeAsync(1000);
    emitMetrics();
    await vi.advanceTimersByTimeAsync(20);
    expect(snapSpy).toHaveBeenCalledTimes(4);

    // Multi-instance preset change delivered via "snapshot" should schedule fetch for BOTH keys.
    const nextSnap = makeSnapshot();
    nextSnap.currentPreset = { ...nextSnap.currentPreset!, id: "preset-xyz", title: "Neon Drift" };
    conn.applySnapshot(nextSnap);
    await vi.advanceTimersByTimeAsync(400);
    expect(snapSpy).toHaveBeenCalledTimes(6);

    // Disabling then re-enabling showThumbnail re-fetches immediately.
    await nowAct.onDidReceiveSettings({
      action: keyA,
      payload: { settings: { showThumbnail: false, refreshIntervalMs: 2000 } },
    } as any);
    await nowAct.onDidReceiveSettings({
      action: keyA,
      payload: { settings: { showThumbnail: true, refreshIntervalMs: 2000 } },
    } as any);
    await vi.advanceTimersByTimeAsync(10);
    expect(snapSpy).toHaveBeenCalledTimes(7);

    // 503 returning after onWillDisappear must not call setImage again.
    const keyC = createMockAction("k-now-c");
    snapSpy.mockReset();
    snapSpy.mockImplementationOnce(
      () =>
        new Promise((_resolve, reject) => {
          resolveDeferred503 = () => reject(new AcidScopeApiError(503, "No frame"));
        }),
    );
    await nowAct.onWillAppear({
      action: keyC,
      payload: { settings: { showThumbnail: true, refreshIntervalMs: 0 } },
    } as any);
    const imagesBeforeDisappear = keyC._images.length;
    await nowAct.onWillDisappear({ action: keyC, payload: { settings: {} } } as any);
    resolveDeferred503!();
    await vi.advanceTimersByTimeAsync(10);
    expect(keyC._images.length).toBe(imagesBeforeDisappear);
  });

  it("pushes live status updates to open Property Inspector and stops after disappear", async () => {
    const conn = makeFakeConnection(makeSnapshot());
    const piMessages: Array<Record<string, unknown>> = [];
    const nextAction = new NextPresetAction(conn, {
      sendToPI: (payload) => {
        piMessages.push(payload as Record<string, unknown>);
      },
      logError: () => {},
    });

    const piKey = createMockAction("pi-1");
    await nextAction.onPropertyInspectorDidAppear({ action: piKey } as any);
    expect(piMessages.at(-1)).toMatchObject({ event: "status", status: "connected" });

    (conn as unknown as { status: string; notify: (reason: string) => void }).status = "unauthorized";
    (conn as unknown as { notify: (reason: string) => void }).notify("status");
    await new Promise((r) => setTimeout(r, 10));
    expect(piMessages.at(-1)).toMatchObject({ event: "status", status: "unauthorized" });

    const countBeforeDisappear = piMessages.length;
    await nextAction.onPropertyInspectorDidDisappear({ action: piKey } as any);
    (conn as unknown as { status: string; notify: (reason: string) => void }).status = "connected";
    (conn as unknown as { notify: (reason: string) => void }).notify("status");
    await new Promise((r) => setTimeout(r, 10));
    expect(piMessages.length).toBe(countBeforeDisappear);
  });

  it("dial actions clear optimisticValue on failure and serialize keypad overrides ahead of pending flushes", async () => {
    vi.useFakeTimers();
    const conn = makeFakeConnection(makeSnapshot());
    const patchSpy = vi.spyOn(conn.client, "patchPlayback");

    const beatAct = new BeatSensitivityDialAction(conn, {
      sendToPI: () => {},
      logError: () => {},
      flushDebounceMs: 60,
    });
    const beatDial = createMockAction("d-beat-fail", "dial");
    await beatAct.onWillAppear({ action: beatDial, payload: { settings: { step: 0.5 } } } as any);

    // Failed dial reset clears optimisticValue so subsequent WS update takes effect.
    patchSpy.mockRejectedValueOnce(new Error("Offline"));
    await beatAct.onDialRotate({ action: beatDial, payload: { ticks: 2, settings: { step: 0.5 } } } as any);
    expect(beatDial._feedbacks.at(-1)).toMatchObject({ value: "2.0x" });
    await beatAct.onDialDown({ action: beatDial, payload: { settings: {} } } as any);
    expect(beatDial._alerts.length).toBe(1);
    expect(beatDial._feedbacks.at(-1)).toMatchObject({ value: "1.0x" });

    // Server sends 2.4x — dial must reflect it instead of staying stuck on optimistic value.
    conn.applyPlayback({ ...conn.state.snapshot!.playback, beatSensitivity: 2.4 });
    await vi.advanceTimersByTimeAsync(10);
    expect(beatDial._feedbacks.at(-1)).toMatchObject({ value: "2.4x" });

    // Dial rotation queued, then keypad override fires before debounce; stale dial value must not overwrite.
    patchSpy.mockImplementation(async (patch) => ({
      ...conn.state.snapshot!.playback,
      ...patch,
    }));
    const durAct = new PresetDurationDialAction(conn, {
      sendToPI: () => {},
      logError: () => {},
      flushDebounceMs: 60,
    });
    const durDial = createMockAction("d-dur", "dial");
    const durKey = createMockAction("k-dur-override", "key");
    await durAct.onWillAppear({ action: durDial, payload: { settings: { step: 10 } } } as any);
    await durAct.onWillAppear({ action: durKey, payload: { settings: { step: 5, keypadMode: "reset" } } } as any);

    await durAct.onDialRotate({ action: durDial, payload: { ticks: 3, settings: { step: 10 } } } as any);
    await durAct.onKeyDown({ action: durKey, payload: { settings: { keypadMode: "reset" } } } as any);
    await vi.advanceTimersByTimeAsync(100);
    expect(patchSpy).toHaveBeenLastCalledWith({ presetDurationSec: 30 });

    // Failed touch reset clears optimisticValue on PresetDurationDialAction.
    patchSpy.mockRejectedValueOnce(new Error("Timeout"));
    await durAct.onTouchTap({ action: durDial, payload: { settings: {} } } as any);
    conn.applyPlayback({ ...conn.state.snapshot!.playback, presetDurationSec: 55 });
    await vi.advanceTimersByTimeAsync(10);
    expect(durDial._feedbacks.at(-1)).toMatchObject({ value: "55s" });
  });

  it("manifest disables automatic states on preset-select and SelectPresetAction clears hidden/empty titles", async () => {
    const manifestPath = path.resolve(
      __dirname,
      "..",
      "com.acidscope.streamdeck.sdPlugin",
      "manifest.json",
    );
    const manifest = JSON.parse(readFileSync(manifestPath, "utf8")) as {
      Actions: Array<{ UUID: string; DisableAutomaticStates?: boolean }>;
    };
    const selectManifest = manifest.Actions.find((a) => a.UUID === "com.acidscope.streamdeck.preset-select");
    expect(selectManifest?.DisableAutomaticStates).toBe(true);

    const conn = makeFakeConnection(makeSnapshot());
    const selectAction = new SelectPresetAction(conn, { sendToPI: () => {}, logError: () => {} });
    const selectKey = createMockAction("k-sel-title");
    await selectAction.onWillAppear({
      action: selectKey,
      payload: { settings: { presetId: "acid-plasma-vortex", presetTitle: "Acid Plasma Vortex", showTitle: true } },
    } as any);
    expect(selectKey._titles.at(-1)).toContain("Acid");

    await selectAction.onDidReceiveSettings({
      action: selectKey,
      payload: { settings: { presetId: "acid-plasma-vortex", presetTitle: "Acid Plasma Vortex", showTitle: false } },
    } as any);
    expect(selectKey._titles.at(-1)).toBe("");

    await selectAction.onDidReceiveSettings({
      action: selectKey,
      payload: { settings: { presetId: "", presetTitle: "", showTitle: true } },
    } as any);
    expect(selectKey._titles.at(-1)).toBe("");
  });
});
