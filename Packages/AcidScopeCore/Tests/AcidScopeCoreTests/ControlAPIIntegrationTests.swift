import AcidScopeProtocol
import AcidScopeRender
import Foundation
import Testing
@testable import AcidScopeControl

@MainActor
struct ControlAPIIntegrationTests {
    @MainActor
    private struct TestHarness {
        let controller: AcidScopeAppController
        let baseURL: URL
        let suiteName: String
        let tempDir: URL
        let defaults: UserDefaults

        func makeClient(token: String? = nil) -> AcidScopeAPIClient {
            AcidScopeAPIClient(baseURL: baseURL, bearerToken: token)
        }

        func tearDown() async {
            await controller.stopControlServerAsync()
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeHarness(seedPresets: Bool = true) async throws -> TestHarness {
        let suiteName = "com.acidscope.tests.api.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw NSError(domain: "Test", code: 1)
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-api-test-\(UUID().uuidString)", isDirectory: true)
        let presetsDir = tempDir.appendingPathComponent("Presets", isDirectory: true)
        let storeURL = tempDir.appendingPathComponent("preset-library.json")
        try FileManager.default.createDirectory(at: presetsDir, withIntermediateDirectories: true)

        if seedPresets {
            let milkA = "author=AcidScope\nfps=60\n[preset00]\n"
            try milkA.write(to: presetsDir.appendingPathComponent("Neon - Alpha Wave [synth].milk"), atomically: true, encoding: .utf8)
            try milkA.write(to: presetsDir.appendingPathComponent("Retro - Beta Tunnel [tunnel].milk"), atomically: true, encoding: .utf8)
            try milkA.write(to: presetsDir.appendingPathComponent("Acid - Gamma Vortex.milk"), atomically: true, encoding: .utf8)
        }

        let controller = AcidScopeAppController(
            userDefaults: defaults,
            presetStoreURL: storeURL,
            autoStartControlServer: false
        )

        var rcSettings = controller.remoteControlSettings
        rcSettings.enabled = true
        rcSettings.localhostOnly = true
        rcSettings.bonjourEnabled = false
        rcSettings.port = 8765
        rcSettings.serverName = "Test API Mac"
        controller.updateRemoteControlSettings(rcSettings, restartIfNeeded: false)

        if seedPresets {
            _ = try await controller.presetManager.addUserFolder(presetsDir)
            controller.rescanPresets()
        }

        guard let boundPort = await controller.startControlServerAsync(overridePort: 0) else {
            throw NSError(domain: "Test", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to start test server"])
        }

        let baseURL = URL(string: "http://127.0.0.1:\(boundPort)")!
        return TestHarness(
            controller: controller,
            baseURL: baseURL,
            suiteName: suiteName,
            tempDir: tempDir,
            defaults: defaults
        )
    }

    private func withHarness(
        seedPresets: Bool = true,
        _ body: @MainActor (TestHarness) async throws -> Void
    ) async throws {
        let harness = try await makeHarness(seedPresets: seedPresets)
        do {
            try await body(harness)
            await harness.tearDown()
        } catch {
            await harness.tearDown()
            throw error
        }
    }

    @Test func exercisesAllRestEndpointsAndSnapshotJPEG() async throws {
        try await withHarness { harness in
            let client = harness.makeClient()

            // Health reports authRequired == false in Slice 4A
            let health = try await client.health()
            #expect(health.serverName == "Test API Mac")
            #expect(health.authRequired == false)
            #expect(health.apiVersion == AcidScopeBonjourConstants.apiVersion)

            // Pair returns 501 when auth provider is disabled in Slice 4A
            do {
                _ = try await client.pair(PairingRequest(pin: "123456", clientName: "CLI", clientType: .cli))
                Issue.record("Expected 501 auth_unavailable in Slice 4A")
            } catch let error as AcidScopeClientError {
                if case .httpError(let status, _) = error {
                    #expect(status == 501)
                } else {
                    Issue.record("Expected httpError(501), got \(error)")
                }
            }

            let state = try await client.getState()
            #expect(state.serverId == harness.controller.serverId)
            #expect(state.presetCount == 3)

            // Presets list & filter
            let allPresets = try await client.listPresets()
            #expect(allPresets.totalCount == 3)
            let synthFiltered = try await client.listPresets(tag: "synth")
            #expect(synthFiltered.totalCount == 1)
            let firstPreset = try #require(allPresets.items.first)

            // Select by slug with omitted transition defaults to soft
            var rawSelectReq = URLRequest(url: harness.baseURL.appendingPathComponent("api/v1/presets/select"))
            rawSelectReq.httpMethod = "POST"
            rawSelectReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            rawSelectReq.httpBody = Data(#"{"presetId":"\#(firstPreset.slug)"}"#.utf8)
            let (rawSelectData, rawSelectResp) = try await URLSession.shared.data(for: rawSelectReq)
            #expect((rawSelectResp as? HTTPURLResponse)?.statusCode == 200)
            let selectedSnapshot = try AcidScopeJSONCodec.makeDecoder().decode(AppStateSnapshot.self, from: rawSelectData)
            #expect(selectedSnapshot.currentPreset?.id == firstPreset.id)

            // Next / Previous / Random (including empty POST body compatibility)
            _ = try await client.nextPreset()
            _ = try await client.previousPreset()
            _ = try await client.randomPreset(PresetRandomRequest(transition: .soft))

            var emptyNextReq = URLRequest(url: harness.baseURL.appendingPathComponent("api/v1/presets/next"))
            emptyNextReq.httpMethod = "POST"
            let (_, emptyNextResp) = try await URLSession.shared.data(for: emptyNextReq)
            #expect((emptyNextResp as? HTTPURLResponse)?.statusCode == 200)

            // Patch preset (favorite, tags, quarantine)
            let patchedPreset = try await client.patchPreset(
                id: firstPreset.slug,
                request: PresetPatchRequest(isFavorite: true, isQuarantined: nil, tags: ["ambient", "favorite-check"])
            )
            #expect(patchedPreset.isFavorite == true)
            #expect(patchedPreset.tags.contains("ambient"))

            let tags = try await client.listTags()
            #expect(tags.contains(where: { $0.tag == "ambient" }))

            // Rescan
            let rescan = try await client.rescanPresets()
            #expect(rescan.totalCount == 3)

            // Playlists CRUD (including omitted presetIds!) + random by playlist slug + 404 on unknown playlist
            var rawPlaylistReq = URLRequest(url: harness.baseURL.appendingPathComponent("api/v1/playlists"))
            rawPlaylistReq.httpMethod = "POST"
            rawPlaylistReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            rawPlaylistReq.httpBody = Data(#"{"name":"Late Night"}"#.utf8)
            let (rawPlaylistData, rawPlaylistResp) = try await URLSession.shared.data(for: rawPlaylistReq)
            #expect((rawPlaylistResp as? HTTPURLResponse)?.statusCode == 201)
            let createdPlaylist = try AcidScopeJSONCodec.makeDecoder().decode(PresetPlaylist.self, from: rawPlaylistData)
            #expect(createdPlaylist.name == "Late Night")
            #expect(createdPlaylist.presetIds.isEmpty)

            let updatedPlaylist = try await client.patchPlaylist(
                id: createdPlaylist.slug,
                request: PlaylistPatchRequest(name: "Midnight Set", presetIds: [firstPreset.slug])
            )
            #expect(updatedPlaylist.name == "Midnight Set")
            #expect(updatedPlaylist.presetIds == [firstPreset.id])

            let randomInPlaylist = try await client.randomPreset(PresetRandomRequest(playlistId: updatedPlaylist.slug))
            #expect(randomInPlaylist.currentPreset?.id == firstPreset.id)

            do {
                _ = try await client.randomPreset(PresetRandomRequest(playlistId: "does-not-exist-playlist"))
                Issue.record("Expected 404 for unknown playlistId in /presets/random")
            } catch let error as AcidScopeClientError {
                if case .notFound = error { } else { Issue.record("Expected notFound, got \(error)") }
            }

            let activeState = try await client.setActivePlaylist(ActivePlaylistSelectRequest(playlistId: updatedPlaylist.id))
            #expect(activeState.activePlaylistId == updatedPlaylist.id)

            let clearedState = try await client.setActivePlaylist(ActivePlaylistSelectRequest(playlistId: nil))
            #expect(clearedState.activePlaylistId == nil)

            try await client.deletePlaylist(id: updatedPlaylist.id)
            #expect(try await client.listPlaylists().isEmpty)

            // Playback patch
            let playback = try await client.patchPlayback(
                PlaybackPatchRequest(
                    isPresetLocked: true,
                    presetDurationSec: 42.0,
                    beatSensitivity: 1.75,
                    hardCutEnabled: true,
                    hardCutSensitivity: 3.1,
                    hardCutDurationSec: 12.0
                )
            )
            #expect(playback.isPresetLocked == true)
            #expect(playback.presetDurationSec == 42.0)
            #expect(playback.hardCutEnabled == true)
            #expect(playback.hardCutSensitivity == 3.1)
            #expect(playback.hardCutDurationSec == 12.0)

            // Audio sources & error propagation
            let sources = try await client.listAudioSources()
            #expect(sources.systemTapAvailable == true)

            do {
                _ = try await client.selectAudioSource(AudioSourceSelectRequest(type: .appTap, identifier: nil))
                Issue.record("Expected 400 for missing appTap identifier")
            } catch let error as AcidScopeClientError {
                if case .httpError(let status, _) = error {
                    #expect(status == 400)
                } else {
                    Issue.record("Expected httpError(400), got \(error)")
                }
            }

            do {
                _ = try await client.selectAudioSource(AudioSourceSelectRequest(type: .appTap, identifier: "com.acidscope.nonexistent-app-xyz"))
                Issue.record("Expected 404 for nonexistent appTap identifier")
            } catch let error as AcidScopeClientError {
                if case .notFound = error { } else { Issue.record("Expected notFound, got \(error)") }
            }

            do {
                _ = try await client.selectAudioSource(AudioSourceSelectRequest(type: .inputDevice, identifier: "nonexistent-device-uid-xyz"))
                Issue.record("Expected 404 for nonexistent inputDevice uid")
            } catch let error as AcidScopeClientError {
                if case .notFound = error { } else { Issue.record("Expected notFound, got \(error)") }
            }

            let audioState = try await client.patchAudioSettings(
                AudioSettingsPatchRequest(
                    gainDb: 3.5,
                    agcEnabled: false,
                    isMuted: true,
                    bassSensitivity: 1.5,
                    midSensitivity: 0.75,
                    trebleSensitivity: 2.0
                )
            )
            #expect(audioState.settings.gainDb == 3.5)
            #expect(audioState.settings.agcEnabled == false)
            #expect(audioState.settings.isMuted == true)
            #expect(audioState.settings.bassSensitivity == 1.5)
            #expect(audioState.settings.midSensitivity == 0.75)
            #expect(audioState.settings.trebleSensitivity == 2.0)

            // Video displays, local patch must NOT open window when closed unless enabled == true
            _ = try await client.listDisplays()
            var toggledOpenCalls: [Bool] = []
            harness.controller.onToggleVisualizerWindow = { toggledOpenCalls.append($0) }

            let closedModeUpdate = try await client.patchLocalVideo(
                LocalVideoPatchRequest(mode: .fullscreen, hudMode: .always, fps: 30)
            )
            #expect(closedModeUpdate.enabled == false)
            #expect(closedModeUpdate.mode == .fullscreen)
            #expect(closedModeUpdate.hudMode == .always)
            #expect(closedModeUpdate.fps == 30)
            #expect(harness.controller.isVisualizerOpen == false)
            #expect(toggledOpenCalls.isEmpty)

            let stayClosedUpdate = try await client.patchLocalVideo(
                LocalVideoPatchRequest(enabled: false, mode: .windowed)
            )
            #expect(stayClosedUpdate.enabled == false)
            #expect(stayClosedUpdate.mode == .windowed)
            #expect(harness.controller.isVisualizerOpen == false)
            #expect(toggledOpenCalls.isEmpty)

            let ndiVideo = try await client.patchNDIVideo(
                NDIVideoPatchRequest(enabled: true, streamName: "Studio Scope", width: 1280, height: 720, fps: 60, pixelFormat: .uyvy)
            )
            #expect(ndiVideo.enabled == true)
            #expect(ndiVideo.streamName == "Studio Scope")
            #expect(ndiVideo.width == 1280)

            // Snapshot returns 503 before any frame is rendered
            do {
                _ = try await client.fetchSnapshotJPEG(width: 240, quality: 70)
                Issue.record("Expected 503 before first rendered frame")
            } catch let error as AcidScopeClientError {
                if case .httpError(let status, _) = error {
                    #expect(status == 503)
                } else {
                    Issue.record("Expected httpError(503), got \(error)")
                }
            }

            // Render a frame into surfacePool and verify GET /api/v1/snapshot.jpg returns valid JPEG
            if let pool = harness.controller.surfacePool {
                let engine = try ProjectMOffscreenEngine(width: 320, height: 180)
                pool.updateSurfaces(from: engine)
                let slot = try engine.renderNextSlot()
                pool.publish(slot: slot)

                let jpeg = try await client.fetchSnapshotJPEG(width: 240, quality: 75)
                #expect(jpeg.count > 16)
                #expect(jpeg[0] == 0xFF && jpeg[1] == 0xD8 && jpeg[2] == 0xFF)
            }
        }
    }

    @Test func webSocketDeliversSnapshotPongEventsStateSyncAndTelemetry() async throws {
        try await withHarness { harness in
            let client = harness.makeClient()
            let allPresets = try await client.listPresets()
            let firstPreset = try #require(allPresets.items.first)
            let playlist = try await client.createPlaylist(PlaylistCreateRequest(name: "WS Set", presetIds: [firstPreset.id]))

            let wsTask = try client.makeWebSocketTask()
            wsTask.resume()
            defer { wsTask.cancel(with: .normalClosure, reason: nil) }

            let decoder = AcidScopeJSONCodec.makeDecoder()
            let encoder = AcidScopeJSONCodec.makeEncoder()

            func receiveEvent() async throws -> WebSocketEvent {
                let message = try await wsTask.receive()
                switch message {
                case .string(let text):
                    return try decoder.decode(WebSocketEvent.self, from: Data(text.utf8))
                case .data(let data):
                    return try decoder.decode(WebSocketEvent.self, from: data)
                @unknown default:
                    throw NSError(domain: "WS", code: 1)
                }
            }

            // 1. Initial state.snapshot
            let initial = try await receiveEvent()
            if case .stateSnapshot(let snapshot) = initial {
                #expect(snapshot.serverId == harness.controller.serverId)
            } else {
                Issue.record("Expected stateSnapshot, got \(initial)")
            }

            // 2. ping -> pong
            let pingData = try encoder.encode(WebSocketCommand.ping(ts: 1_734_738_000))
            try await wsTask.send(.string(String(decoding: pingData, as: UTF8.self)))
            let pongEvent = try await receiveEvent()
            #expect(pongEvent == .pong(1_734_738_000))

            // 3. Subscribe to audio.levels and metrics
            let subData = try encoder.encode(WebSocketCommand.subscribe(channels: [.state, .audioLevels, .metrics]))
            try await wsTask.send(.string(String(decoding: subData, as: UTF8.self)))
            try await Task.sleep(for: .milliseconds(50))

            // 4. Select preset, activate then clear playlist (must emit state.snapshot!), patch favorite
            _ = try await client.selectPreset(PresetSelectRequest(presetId: firstPreset.id))
            _ = try await client.setActivePlaylist(ActivePlaylistSelectRequest(playlistId: playlist.id))
            _ = try await client.setActivePlaylist(ActivePlaylistSelectRequest(playlistId: nil))
            _ = try await client.patchPreset(id: firstPreset.id, request: PresetPatchRequest(isFavorite: true))

            // 5. Playback + audio.levels + metrics.updated
            _ = try await client.patchPlayback(PlaybackPatchRequest(isPresetLocked: true))
            let testLevels = AudioLevels(rmsL: 0.4, rmsR: 0.35, peakL: 0.8, peakR: 0.75, bass: 0.6, mid: 0.4, treble: 0.2, isSilent: false)
            let testMetrics = RenderMetrics(renderFps: 60, gpuFrameMs: 4.2, ndiReceiverCount: 0, droppedFrames: 0)
            await harness.controller.webSocketHub.publishAudioLevels(testLevels)
            await harness.controller.webSocketHub.publishMetrics(testMetrics)

            var sawClearedPlaylist = false
            var sawUpdatedFavorite = false
            var sawPlayback = false
            var sawLevels = false
            var sawMetrics = false

            for _ in 0..<15 where !(sawClearedPlaylist && sawUpdatedFavorite && sawPlayback && sawLevels && sawMetrics) {
                let evt = try await receiveEvent()
                switch evt {
                case .stateSnapshot(let s):
                    if s.activePlaylistId == nil && s.currentPreset?.id == firstPreset.id {
                        sawClearedPlaylist = true
                    }
                    if s.currentPreset?.id == firstPreset.id && s.currentPreset?.isFavorite == true {
                        sawUpdatedFavorite = true
                    }
                case .playbackUpdated(let p):
                    if p.isPresetLocked { sawPlayback = true }
                case .audioLevels(let l):
                    if l == testLevels { sawLevels = true }
                case .metricsUpdated(let m):
                    if m == testMetrics { sawMetrics = true }
                default:
                    break
                }
            }
            #expect(sawClearedPlaylist == true)
            #expect(sawUpdatedFavorite == true)
            #expect(sawPlayback == true)
            #expect(sawLevels == true)
            #expect(sawMetrics == true)
        }
    }
}
