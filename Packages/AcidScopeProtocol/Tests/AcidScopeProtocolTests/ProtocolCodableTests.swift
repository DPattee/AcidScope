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
            activePlaylistId: "pl-1",
            activePlaylistName: "Late Night",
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
        #expect(try roundTrip(PresetRandomRequest(favoritesOnly: true, playlistId: "pl-1", tag: "retro", transition: .soft)) == PresetRandomRequest(favoritesOnly: true, playlistId: "pl-1", tag: "retro", transition: .soft))
        #expect(try roundTrip(PresetPatchRequest(isFavorite: true, isQuarantined: false, tags: ["retro", "tunnel"])) == PresetPatchRequest(isFavorite: true, isQuarantined: false, tags: ["retro", "tunnel"]))
        #expect(try roundTrip(PresetRescanResponse(totalCount: 15, addedCount: 2)) == PresetRescanResponse(totalCount: 15, addedCount: 2))
        let playlist = PresetPlaylist(id: "pl-1", name: "Warmup", presetIds: ["p1", "p2"], createdAt: now, updatedAt: now)
        #expect(try roundTrip(playlist) == playlist)
        #expect(try roundTrip(PlaylistCreateRequest(name: "Warmup", presetIds: ["p1"])) == PlaylistCreateRequest(name: "Warmup", presetIds: ["p1"]))
        let omittedPresetIds = try decoder.decode(PlaylistCreateRequest.self, from: Data(#"{"name":"My Set"}"#.utf8))
        #expect(omittedPresetIds == PlaylistCreateRequest(name: "My Set", presetIds: []))
        let omittedTransition = try decoder.decode(PresetSelectRequest.self, from: Data(#"{"presetId":"alpha-wave"}"#.utf8))
        #expect(omittedTransition == PresetSelectRequest(presetId: "alpha-wave", transition: .soft))
        #expect(try roundTrip(PlaylistPatchRequest(name: "Main Set", presetIds: ["p2", "p1"])) == PlaylistPatchRequest(name: "Main Set", presetIds: ["p2", "p1"]))
        #expect(try roundTrip(ActivePlaylistSelectRequest(playlistId: "pl-1")) == ActivePlaylistSelectRequest(playlistId: "pl-1"))
        #expect(try roundTrip(ActivePlaylistSelectRequest(playlistId: nil)) == ActivePlaylistSelectRequest(playlistId: nil))
        #expect(try roundTrip(TagSummary(tag: "retro", count: 4)) == TagSummary(tag: "retro", count: 4))
        #expect(try roundTrip(PlaybackPatchRequest(isPresetLocked: true, hardCutSensitivity: 2.8, hardCutDurationSec: 15.0, meshWidth: 48)) == PlaybackPatchRequest(isPresetLocked: true, hardCutSensitivity: 2.8, hardCutDurationSec: 15.0, meshWidth: 48))
        #expect(try roundTrip(AudioSourceSelectRequest(type: .appTap, identifier: "com.apple.Music", channelOffset: 0)) == AudioSourceSelectRequest(type: .appTap, identifier: "com.apple.Music", channelOffset: 0))
        #expect(try roundTrip(AudioSettingsPatchRequest(gainDb: -3.5, agcEnabled: false, isMuted: true)) == AudioSettingsPatchRequest(gainDb: -3.5, agcEnabled: false, isMuted: true))
        let bandSettings = AudioSettings(
            gainDb: 2.0,
            agcEnabled: true,
            isMuted: false,
            bassSensitivity: 1.8,
            midSensitivity: 0.7,
            trebleSensitivity: 2.4
        )
        #expect(try roundTrip(bandSettings) == bandSettings)
        let bandPatch = AudioSettingsPatchRequest(
            gainDb: -1.5,
            agcEnabled: true,
            isMuted: false,
            bassSensitivity: 1.5,
            midSensitivity: 0.9,
            trebleSensitivity: 2.1
        )
        #expect(try roundTrip(bandPatch) == bandPatch)
        let legacyAudioSettingsJSON = """
        {
          "gainDb": 1.5,
          "agcEnabled": false,
          "isMuted": true
        }
        """
        let decodedLegacyAudio = try decoder.decode(AudioSettings.self, from: Data(legacyAudioSettingsJSON.utf8))
        #expect(decodedLegacyAudio == AudioSettings(gainDb: 1.5, agcEnabled: false, isMuted: true, bassSensitivity: 1.0, midSensitivity: 1.0, trebleSensitivity: 1.0))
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

        let playlist = PresetPlaylist(
            id: "pl-1",
            name: "Late Night",
            presetIds: [preset.id],
            createdAt: Date(timeIntervalSince1970: 1_734_738_000),
            updatedAt: Date(timeIntervalSince1970: 1_734_738_000)
        )
        let events: [WebSocketEvent] = [
            .stateSnapshot(snapshot),
            .presetChanged(PresetChangedPayload(currentPreset: preset, historyIndex: 1, transition: .soft)),
            .playlistsUpdated([playlist]),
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

        let playlistsJSON = String(decoding: try encoder.encode(WebSocketEvent.playlistsUpdated([playlist])), as: UTF8.self)
        #expect(playlistsJSON.contains("\"type\":\"playlists.updated\""))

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

    @Test func legacyAppStateSnapshotDecodesWithoutActivePlaylistFields() throws {
        let legacyJSON = """
        {
          "serverId": "srv-1",
          "serverName": "Mac",
          "updatedAt": "2024-12-21T00:00:00Z",
          "playback": {
            "isPaused": false,
            "isPresetLocked": false,
            "isShuffled": false,
            "presetDurationSec": 30.0,
            "softCutDurationSec": 3.0,
            "beatSensitivity": 1.0,
            "hardCutEnabled": false,
            "meshWidth": 48,
            "meshHeight": 36
          },
          "historyIndex": 0,
          "presetCount": 10,
          "audio": {
            "activeSource": {
              "type": "systemTap",
              "displayName": "System Audio",
              "channelOffset": 0
            },
            "settings": {
              "gainDb": 0.0,
              "agcEnabled": true,
              "isMuted": false
            },
            "systemTapAvailable": true,
            "permissionStatus": "granted",
            "isSilent": false
          },
          "video": {
            "local": {
              "enabled": true,
              "mode": "windowed",
              "hudMode": "auto",
              "fps": 60
            },
            "ndi": {
              "enabled": false,
              "streamName": "AcidScope",
              "width": 1920,
              "height": 1080,
              "fps": 60,
              "pixelFormat": "uyvy",
              "includeAudio": false,
              "hudBurnIn": false,
              "pauseWhenNoReceivers": true,
              "receiverCount": 0
            }
          },
          "metrics": {
            "renderFps": 60,
            "gpuFrameMs": 3.0,
            "ndiReceiverCount": 0,
            "droppedFrames": 0
          }
        }
        """
        let decoded = try decoder.decode(AppStateSnapshot.self, from: Data(legacyJSON.utf8))
        #expect(decoded.activePlaylistId == nil)
        #expect(decoded.activePlaylistSlug == nil)
        #expect(decoded.activePlaylistName == nil)
        #expect(decoded.presetCount == 10)
    }

    @Test func slugifiesDisplayNamesForRESTAndCLI() throws {
        // Spaces
        #expect(AcidScopeSlug.make(from: "Cyber Grid Horizon") == "cyber-grid-horizon")
        #expect(AcidScopeSlug.make(from: "  Too   Many    Spaces  ") == "too-many-spaces")

        // Emojis & emoji-only fallback
        #expect(AcidScopeSlug.make(from: "Club Set 🔥") == "club-set")
        #expect(AcidScopeSlug.make(from: "🔥Club🚀Set🎶") == "club-set")
        #expect(AcidScopeSlug.make(from: "🔥🔥🔥", fallback: "playlist-12345678") == "playlist-12345678")
        #expect(AcidScopeSlug.make(from: "🔥🔥🔥", fallback: "!!!") == "item")
        #expect(AcidScopeSlug.normalize("🔥🔥🔥") == nil)

        // Punctuation, apostrophes, URL-reserved & CLI-unsafe chars
        #expect(AcidScopeSlug.make(from: "Acid/Scope: v2.1 (Remix) & More?!") == "acid-scope-v2-1-remix-more")
        #expect(AcidScopeSlug.make(from: "Don't Stop — 80's Mix") == "dont-stop-80s-mix")
        #expect(AcidScopeSlug.make(from: "---Trim Me---") == "trim-me")

        // Diacritics, transliterations & fullwidth characters
        #expect(AcidScopeSlug.make(from: "Café & Crème Brûlée") == "cafe-creme-brulee")
        #expect(AcidScopeSlug.make(from: "Über Straße") == "uber-strasse")
        #expect(AcidScopeSlug.make(from: "Ｆｕｌｌｗｉｄｔｈ　１２３") == "fullwidth-123")

        // Validation & uniqueness
        #expect(AcidScopeSlug.isValid("club-set-2") == true)
        #expect(AcidScopeSlug.isValid("") == false)
        #expect(AcidScopeSlug.isValid("-leading") == false)
        #expect(AcidScopeSlug.isValid("trailing-") == false)
        #expect(AcidScopeSlug.isValid("double--hyphen") == false)
        #expect(AcidScopeSlug.isValid("Has Spaces") == false)
        #expect(AcidScopeSlug.isValid("Upper") == false)
        #expect(AcidScopeSlug.isValid("emoji-🔥") == false)

        #expect(AcidScopeSlug.unique(base: "Club Set 🔥", existing: []) == "club-set")
        #expect(AcidScopeSlug.unique(base: "Club Set 🔥", existing: ["club-set"]) == "club-set-2")
        #expect(AcidScopeSlug.unique(base: "Club Set 🔥", existing: ["club-set", "club-set-2"]) == "club-set-3")

        // Codable round-trip with explicit slugs
        let now = Date(timeIntervalSince1970: 1_734_738_000)
        let explicitPreset = PresetInfo(
            id: "abc12345",
            slug: "tunnel-2",
            title: "Tunnel",
            folder: "Starter",
            fileName: "Tunnel.milk"
        )
        #expect(try roundTrip(explicitPreset) == explicitPreset)
        #expect(try roundTrip(explicitPreset).slug == "tunnel-2")
        let encodedPresetJSON = String(decoding: try encoder.encode(explicitPreset), as: UTF8.self)
        #expect(!encodedPresetJSON.contains("\"playCount\""))

        let explicitPlaylist = PresetPlaylist(
            id: "pl-12345678",
            slug: "club-set-2",
            name: "Club Set 🔥",
            presetIds: ["abc12345"],
            createdAt: now,
            updatedAt: now
        )
        #expect(try roundTrip(explicitPlaylist) == explicitPlaylist)
        #expect(try roundTrip(explicitPlaylist).slug == "club-set-2")

        // Legacy JSON without slug derives valid slugs automatically
        let legacyPresetJSON = """
        {
          "id": "deadbeef1234",
          "title": "Don't Stop 🚀!",
          "folder": "Starter",
          "fileName": "Don't Stop.milk",
          "isFavorite": false,
          "isQuarantined": false,
          "playCount": 3
        }
        """
        let decodedPreset = try decoder.decode(PresetInfo.self, from: Data(legacyPresetJSON.utf8))
        #expect(decodedPreset.slug == "dont-stop")
        #expect(decodedPreset.tags.isEmpty)

        let legacyPlaylistJSON = """
        {
          "id": "12345678-abcd",
          "name": "🔥🔥🔥",
          "presetIds": ["deadbeef1234"],
          "createdAt": "2024-12-21T00:00:00Z",
          "updatedAt": "2024-12-21T00:00:00Z"
        }
        """
        let decodedPlaylist = try decoder.decode(PresetPlaylist.self, from: Data(legacyPlaylistJSON.utf8))
        #expect(decodedPlaylist.slug == "playlist-12345678")
    }
}
