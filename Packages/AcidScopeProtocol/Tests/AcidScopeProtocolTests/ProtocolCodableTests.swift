import Foundation
import Testing
@testable import AcidScopeProtocol

struct ProtocolCodableTests {
    private let encoder = AcidScopeJSONCodec.makeEncoder()
    private let decoder = AcidScopeJSONCodec.makeDecoder()

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        let data = try encoder.encode(value)
        return try decoder.decode(T.self, from: data)
    }

    @Test func healthAndErrorRoundTrip() throws {
        let health = HealthResponse(serverId: "srv-1", serverName: "Studio Mac", version: "0.1.0", apiVersion: 1, authRequired: true)
        #expect(try roundTrip(health) == health)

        let err = APIErrorResponse(error: "Unauthorized", code: "AUTH_REQUIRED", message: "Missing bearer token")
        #expect(try roundTrip(err) == err)
    }

    @Test func pairingURLBuildAndParse() {
        let original = AcidScopePairingURL(serverId: "abc-123", host: "192.168.1.42", port: 8765, pin: "482910")
        let parsed = AcidScopePairingURL.parse(original.url.absoluteString)
        #expect(parsed == original)
        #expect(parsed?.baseURL?.absoluteString == "http://192.168.1.42:8765")
        #expect(AcidScopePairingURL.parse("acidscope://pair?id=x&host=y&port=8765&pin=12ab") == nil)
        #expect(AcidScopePairingURL.parse("https://example.com") == nil)

        let txt = AcidScopeBonjourConstants.makeTXTRecord(serverId: "abc-123")
        #expect(txt["ver"] == "1")
        #expect(txt["id"] == "abc-123")
        #expect(txt["ws"] == "/api/v1/ws")
        #expect(txt["auth"] == "bearer")
    }

    @Test func appStateSnapshotRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_734_738_000)
        let preset = PresetInfo(
            id: "0123456789abcdef",
            title: "Neon Oscilloscope",
            author: "AcidScope",
            folder: "Starter",
            fileName: "AcidScope - Neon Oscilloscope.milk",
            isFavorite: true,
            isQuarantined: false,
            playCount: 7,
            tags: ["retro", "oscilloscope"]
        )
        let snapshot = AppStateSnapshot(
            serverId: "srv-1",
            serverName: "Studio Mac — AcidScope",
            updatedAt: now,
            playback: PlaybackState(
                isPaused: false,
                isPresetLocked: true,
                isShuffled: true,
                presetDurationSec: 25,
                softCutDurationSec: 2.5,
                beatSensitivity: 1.3,
                hardCutEnabled: true,
                hardCutSensitivity: 3.1,
                hardCutDurationSec: 12.5,
                meshWidth: 64,
                meshHeight: 48
            ),
            currentPreset: preset,
            historyIndex: 2,
            presetCount: 15,
            audio: AudioState(
                activeSource: ActiveAudioSource(
                    type: .ndi,
                    identifier: "MACBOOK (Test)",
                    displayName: "NDI: Test",
                    channelOffset: 0,
                    sampleRate: 48_000,
                    channels: 2,
                    ndiConnectionState: .connected
                ),
                settings: AudioSettings(gainDb: 3.0, agcEnabled: true, isMuted: false),
                systemTapAvailable: true,
                permissionStatus: .granted,
                isSilent: false
            ),
            video: VideoState(
                local: LocalVideoState(enabled: true, mode: .borderlessFullscreen, displayId: "main", hudMode: .auto, fps: 60),
                ndi: NDIVideoState(
                    enabled: true,
                    streamName: "AcidScope",
                    groups: "Public",
                    width: 1920,
                    height: 1080,
                    fps: 60,
                    pixelFormat: .uyvy,
                    includeAudio: true,
                    hudBurnIn: false,
                    pauseWhenNoReceivers: true,
                    receiverCount: 2
                )
            ),
            metrics: RenderMetrics(renderFps: 59.9, gpuFrameMs: 4.2, ndiReceiverCount: 2, droppedFrames: 0)
        )

        #expect(try roundTrip(snapshot) == snapshot)
    }

    @Test func presetAudioVideoAuthDTOsRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_734_738_000)
        #expect(try roundTrip(PresetSelectRequest(presetId: "p1", transition: .hard)) == PresetSelectRequest(presetId: "p1", transition: .hard))
        #expect(try roundTrip(PresetRandomRequest(favoritesOnly: true, transition: .soft)) == PresetRandomRequest(favoritesOnly: true, transition: .soft))
        #expect(try roundTrip(PresetPatchRequest(isFavorite: true, isQuarantined: false)) == PresetPatchRequest(isFavorite: true, isQuarantined: false))
        #expect(try roundTrip(PresetRescanResponse(totalCount: 15, addedCount: 2)) == PresetRescanResponse(totalCount: 15, addedCount: 2))
        #expect(try roundTrip(PlaybackPatchRequest(isPresetLocked: true, hardCutSensitivity: 2.8, hardCutDurationSec: 15.0, meshWidth: 48)) == PlaybackPatchRequest(isPresetLocked: true, hardCutSensitivity: 2.8, hardCutDurationSec: 15.0, meshWidth: 48))
        #expect(try roundTrip(AudioSourceSelectRequest(type: .appTap, identifier: "com.apple.Music", channelOffset: 0)) == AudioSourceSelectRequest(type: .appTap, identifier: "com.apple.Music", channelOffset: 0))
        #expect(try roundTrip(AudioSettingsPatchRequest(gainDb: -3.5, agcEnabled: false, isMuted: true)) == AudioSettingsPatchRequest(gainDb: -3.5, agcEnabled: false, isMuted: true))
        #expect(try roundTrip(LocalVideoPatchRequest(enabled: true, mode: .fullscreen, displayId: "1", hudMode: .always, fps: 120)) == LocalVideoPatchRequest(enabled: true, mode: .fullscreen, displayId: "1", hudMode: .always, fps: 120))
        #expect(try roundTrip(NDIVideoPatchRequest(enabled: true, streamName: "Stage", width: 1920, height: 1080, fps: 60, pixelFormat: .bgra, includeAudio: false)) == NDIVideoPatchRequest(enabled: true, streamName: "Stage", width: 1920, height: 1080, fps: 60, pixelFormat: .bgra, includeAudio: false))
        #expect(try roundTrip(PairingRequest(pin: "123456", clientName: "iPhone", clientType: .ios)) == PairingRequest(pin: "123456", clientName: "iPhone", clientType: .ios))
        #expect(try roundTrip(PairingResponse(clientId: "c1", token: "tok", serverId: "s1", serverName: "Mac")) == PairingResponse(clientId: "c1", token: "tok", serverId: "s1", serverName: "Mac"))
        #expect(try roundTrip(ClientInfo(clientId: "c1", clientName: "CLI", clientType: .cli, createdAt: now, lastSeenAt: now)) == ClientInfo(clientId: "c1", clientName: "CLI", clientType: .cli, createdAt: now, lastSeenAt: now))
        #expect(try roundTrip(DisplayDescriptor(displayId: "1", name: "Built-in", width: 3024, height: 1964, scaleFactor: 2.0, isMain: true)) == DisplayDescriptor(displayId: "1", name: "Built-in", width: 3024, height: 1964, scaleFactor: 2.0, isMain: true))
    }

    @Test func webSocketEventsAndCommandsRoundTrip() throws {
        let preset = PresetInfo(id: "id1", title: "Tunnel", folder: "Starter", fileName: "AcidScope - Tunnel.milk")
        let audio = AudioState(activeSource: ActiveAudioSource(type: .systemTap, displayName: "System Audio"))
        let sources = AudioSourcesResponse(
            systemTapAvailable: true,
            permissionStatus: .granted,
            runningApps: [RunningAudioApp(pid: 123, bundleId: "com.apple.Music", name: "Music")],
            inputDevices: [AudioInputDevice(uid: "mic-1", name: "MacBook Mic", channelCount: 1, sampleRate: 48_000, isDefault: true)],
            ndiSources: [NDISourceDescriptor(name: "Test Patterns", urlAddress: "127.0.0.1:5960")]
        )
        let levels = AudioLevels(rmsL: 0.3, rmsR: 0.28, peakL: 0.8, peakR: 0.75, bass: 0.7, mid: 0.4, treble: 0.2, isSilent: false)
        let metrics = RenderMetrics(renderFps: 60, gpuFrameMs: 3.1, ndiReceiverCount: 1, droppedFrames: 0)
        let snapshot = AppStateSnapshot(serverId: "s", serverName: "Mac", updatedAt: Date(timeIntervalSince1970: 1_734_738_000), audio: audio)

        let events: [WebSocketEvent] = [
            .stateSnapshot(snapshot),
            .presetChanged(PresetChangedPayload(currentPreset: preset, historyIndex: 1, transition: .soft)),
            .playbackUpdated(PlaybackState()),
            .audioUpdated(audio),
            .audioSourcesChanged(sources),
            .audioLevels(levels),
            .videoUpdated(VideoState()),
            .metricsUpdated(metrics),
            .pong(1_734_738_000)
        ]

        for event in events {
            #expect(try roundTrip(event) == event)
        }

        // Verify exact discriminator strings per Section 5.5.5
        let levelJSON = String(decoding: try encoder.encode(WebSocketEvent.audioLevels(levels)), as: UTF8.self)
        #expect(levelJSON.contains("\"type\":\"audio.levels\""))

        let cmd1 = WebSocketCommand.subscribe(channels: [.state, .audioLevels, .metrics])
        let cmd2 = WebSocketCommand.ping(ts: 1_734_738_000)
        #expect(try roundTrip(cmd1) == cmd1)
        #expect(try roundTrip(cmd2) == cmd2)
        let cmdJSON = String(decoding: try encoder.encode(cmd1), as: UTF8.self)
        #expect(cmdJSON.contains("\"audio.levels\""))
    }

    @Test func legacyPlaybackStateDecodesWithDefaultHardCutSettings() throws {
        let legacyJSON = """
        {
          "isPaused": false,
          "isPresetLocked": true,
          "isShuffled": false,
          "presetDurationSec": 35.0,
          "softCutDurationSec": 2.0,
          "beatSensitivity": 1.2,
          "hardCutEnabled": true,
          "meshWidth": 48,
          "meshHeight": 36
        }
        """
        let decoded = try decoder.decode(PlaybackState.self, from: Data(legacyJSON.utf8))
        #expect(decoded.hardCutEnabled == true)
        #expect(decoded.hardCutSensitivity == 2.0)
        #expect(decoded.hardCutDurationSec == 20.0)
        #expect(decoded.presetDurationSec == 35.0)
    }
}
