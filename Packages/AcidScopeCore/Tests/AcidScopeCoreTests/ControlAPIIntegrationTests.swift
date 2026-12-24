import AcidScopeProtocol
import AcidScopeRender
import Foundation
import Testing
@testable import AcidScopeControl

private struct StubTokenAuthProvider: ControlAuthProvider {
    let validToken: String
    nonisolated var authRequired: Bool { true }

    func authenticate(bearerToken: String) async -> AuthenticatedClient? {
        guard bearerToken == validToken else { return nil }
        return .paired(
            ClientInfo(
                clientId: "stub-client",
                clientName: "Stub",
                clientType: .cli,
                createdAt: Date(),
                lastSeenAt: Date()
            )
        )
    }

    func pair(request: PairingRequest) async throws -> PairingResponse {
        throw AuthError.unavailable("Disabled in stub.")
    }

    func listClients() async -> [ClientInfo] { [] }
    func revokeClient(id: String) async -> Bool { false }
}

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

    private func makeHarness(
        seedPresets: Bool = true,
        authProvider: (any ControlAuthProvider)? = nil
    ) async throws -> TestHarness {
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
            autoStartControlServer: false,
            authProvider: authProvider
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
            if let alpha = controller.presets.first(where: { $0.fileName == "Neon - Alpha Wave [synth].milk" }) {
                controller.addTag("synth", to: alpha.id)
            }
            if let beta = controller.presets.first(where: { $0.fileName == "Retro - Beta Tunnel [tunnel].milk" }) {
                controller.addTag("tunnel", to: beta.id)
            }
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
        authProvider: (any ControlAuthProvider)? = nil,
        _ body: @MainActor (TestHarness) async throws -> Void
    ) async throws {
        let harness = try await makeHarness(seedPresets: seedPresets, authProvider: authProvider)
        do {
            try await body(harness)
            await harness.tearDown()
        } catch {
            await harness.tearDown()
            throw error
        }
    }

    @Test func exercisesImplementedRestEndpointsAndRejectsRemovedOnes() async throws {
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

            // Visualizer lifecycle start / stop (Option B)
            var toggledOpenCalls: [Bool] = []
            harness.controller.onToggleVisualizerWindow = { toggledOpenCalls.append($0) }

            _ = try await client.patchPlayback(PlaybackPatchRequest(isPaused: true))
            #expect(harness.controller.playback.isPaused == true)

            var emptyStartReq = URLRequest(url: harness.baseURL.appendingPathComponent("api/v1/visualizer/start"))
            emptyStartReq.httpMethod = "POST"
            let (emptyStartData, emptyStartResp) = try await URLSession.shared.data(for: emptyStartReq)
            #expect((emptyStartResp as? HTTPURLResponse)?.statusCode == 200)
            let startedSnapshot = try AcidScopeJSONCodec.makeDecoder().decode(AppStateSnapshot.self, from: emptyStartData)
            #expect(startedSnapshot.video.local.enabled == true)
            #expect(startedSnapshot.playback.isPaused == false)
            #expect(harness.controller.isVisualizerOpen == true)
            #expect(toggledOpenCalls == [true])

            let ndiStarted = try await client.startVisualizer(VisualizerLifecycleRequest(local: false, ndi: true))
            #expect(ndiStarted.video.local.enabled == true)
            #expect(ndiStarted.video.ndi.enabled == true)
            #expect(toggledOpenCalls == [true])

            let localStopped = try await client.stopVisualizer(VisualizerLifecycleRequest(local: true))
            #expect(localStopped.video.local.enabled == false)
            #expect(localStopped.video.ndi.enabled == true)
            #expect(toggledOpenCalls == [true, false])

            var emptyStopReq = URLRequest(url: harness.baseURL.appendingPathComponent("api/v1/visualizer/stop"))
            emptyStopReq.httpMethod = "POST"
            let (emptyStopData, emptyStopResp) = try await URLSession.shared.data(for: emptyStopReq)
            #expect((emptyStopResp as? HTTPURLResponse)?.statusCode == 200)
            let stoppedSnapshot = try AcidScopeJSONCodec.makeDecoder().decode(AppStateSnapshot.self, from: emptyStopData)
            #expect(stoppedSnapshot.video.local.enabled == false)
            #expect(stoppedSnapshot.video.ndi.enabled == false)

            // Presets list & filter (removed folder query param must be ignored)
            let allPresets = try await client.listPresets()
            #expect(allPresets.totalCount == 3)
            let synthFiltered = try await client.listPresets(tag: "synth")
            #expect(synthFiltered.totalCount == 1)
            let firstPreset = try #require(allPresets.items.first)

            let folderReq = URLRequest(url: URL(string: "\(harness.baseURL.absoluteString)/api/v1/presets?folder=NonexistentFolder")!)
            let (folderData, folderResp) = try await URLSession.shared.data(for: folderReq)
            #expect((folderResp as? HTTPURLResponse)?.statusCode == 200)
            let folderList = try AcidScopeJSONCodec.makeDecoder().decode(PresetListResponse.self, from: folderData)
            #expect(folderList.totalCount == 3)

            // Select by slug with omitted transition defaults to soft
            var rawSelectReq = URLRequest(url: harness.baseURL.appendingPathComponent("api/v1/presets/select"))
            rawSelectReq.httpMethod = "POST"
            rawSelectReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            rawSelectReq.httpBody = Data(#"{"presetId":"\#(firstPreset.slug)"}"#.utf8)
            let (rawSelectData, rawSelectResp) = try await URLSession.shared.data(for: rawSelectReq)
            #expect((rawSelectResp as? HTTPURLResponse)?.statusCode == 200)
            let selectedSnapshot = try AcidScopeJSONCodec.makeDecoder().decode(AppStateSnapshot.self, from: rawSelectData)
            #expect(selectedSnapshot.currentPreset?.id == firstPreset.id)

            // Next / Previous (including empty POST body compatibility) / Random
            _ = try await client.nextPreset()
            _ = try await client.previousPreset()
            _ = try await client.randomPreset(PresetRandomRequest(transition: .soft))

            var emptyNextReq = URLRequest(url: harness.baseURL.appendingPathComponent("api/v1/presets/next"))
            emptyNextReq.httpMethod = "POST"
            let (_, emptyNextResp) = try await URLSession.shared.data(for: emptyNextReq)
            #expect((emptyNextResp as? HTTPURLResponse)?.statusCode == 200)

            // Tags list
            let tags = try await client.listTags()
            #expect(tags.contains(where: { $0.tag == "synth" }))

            // Seed playlist via controller to test kept playlist endpoints & random by playlist slug
            let createdPlaylist = try #require(
                harness.controller.createPlaylist(name: "Midnight Set", presetIds: [firstPreset.id])
            )
            let listedPlaylists = try await client.listPlaylists()
            #expect(listedPlaylists.contains(where: { $0.id == createdPlaylist.id }))

            let randomInPlaylist = try await client.randomPreset(PresetRandomRequest(playlistId: createdPlaylist.slug))
            #expect(randomInPlaylist.currentPreset?.id == firstPreset.id)

            do {
                _ = try await client.randomPreset(PresetRandomRequest(playlistId: "does-not-exist-playlist"))
                Issue.record("Expected 404 for unknown playlistId in /presets/random")
            } catch let error as AcidScopeClientError {
                if case .notFound = error { } else { Issue.record("Expected notFound, got \(error)") }
            }

            let activeState = try await client.setActivePlaylist(ActivePlaylistSelectRequest(playlistId: createdPlaylist.id))
            #expect(activeState.activePlaylistId == createdPlaylist.id)

            let clearedState = try await client.setActivePlaylist(ActivePlaylistSelectRequest(playlistId: nil))
            #expect(clearedState.activePlaylistId == nil)

            harness.controller.deletePlaylist(id: createdPlaylist.id)
            #expect(try await client.listPlaylists().isEmpty)

            // Playback patch (kept fields apply; removed fields in raw JSON are ignored)
            let originalPlayback = harness.controller.playback
            let playback = try await client.patchPlayback(
                PlaybackPatchRequest(
                    isPresetLocked: true,
                    presetDurationSec: 42.0,
                    softCutDurationSec: 4.5,
                    beatSensitivity: 1.75
                )
            )
            #expect(playback.isPresetLocked == true)
            #expect(playback.presetDurationSec == 42.0)
            #expect(playback.softCutDurationSec == 4.5)
            #expect(playback.beatSensitivity == 1.75)

            var rawPlaybackReq = URLRequest(url: harness.baseURL.appendingPathComponent("api/v1/playback"))
            rawPlaybackReq.httpMethod = "PATCH"
            rawPlaybackReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            rawPlaybackReq.httpBody = Data(#"{"hardCutEnabled":true,"hardCutSensitivity":9.0,"hardCutDurationSec":5.0,"meshWidth":128,"meshHeight":96}"#.utf8)
            let (rawPlaybackData, rawPlaybackResp) = try await URLSession.shared.data(for: rawPlaybackReq)
            #expect((rawPlaybackResp as? HTTPURLResponse)?.statusCode == 200)
            let afterIgnoredPatch = try AcidScopeJSONCodec.makeDecoder().decode(PlaybackState.self, from: rawPlaybackData)
            #expect(afterIgnoredPatch.hardCutEnabled == originalPlayback.hardCutEnabled)
            #expect(afterIgnoredPatch.hardCutSensitivity == originalPlayback.hardCutSensitivity)
            #expect(afterIgnoredPatch.hardCutDurationSec == originalPlayback.hardCutDurationSec)
            #expect(afterIgnoredPatch.meshWidth == originalPlayback.meshWidth)
            #expect(afterIgnoredPatch.meshHeight == originalPlayback.meshHeight)

            // Audio mute toggle preserves existing audio settings
            harness.controller.updateAudioSettings(
                AudioSettings(
                    gainDb: 3.5,
                    agcEnabled: false,
                    isMuted: false,
                    bassSensitivity: 1.5,
                    midSensitivity: 0.75,
                    trebleSensitivity: 2.0
                )
            )
            let mutedState = try await client.setAudioMuted(AudioMuteRequest(isMuted: true))
            #expect(mutedState.settings.isMuted == true)
            #expect(mutedState.settings.gainDb == 3.5)
            #expect(mutedState.settings.agcEnabled == false)
            #expect(mutedState.settings.bassSensitivity == 1.5)
            #expect(mutedState.settings.midSensitivity == 0.75)
            #expect(mutedState.settings.trebleSensitivity == 2.0)

            let unmutedState = try await client.setAudioMuted(AudioMuteRequest(isMuted: false))
            #expect(unmutedState.settings.isMuted == false)
            #expect(unmutedState.settings.gainDb == 3.5)

            // Snapshot returns 503 before any frame is rendered
            do {
                _ = try await client.fetchSnapshotJPEG(width: 240)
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

                let jpeg = try await client.fetchSnapshotJPEG(width: 240)
                #expect(jpeg.count > 16)
                #expect(jpeg[0] == 0xFF && jpeg[1] == 0xD8 && jpeg[2] == 0xFF)
            }

            // Confirm all removed REST routes return 404
            let removedRoutes: [(String, String)] = [
                ("GET", "api/v1/auth/clients"),
                ("DELETE", "api/v1/auth/clients/test-client"),
                ("POST", "api/v1/presets/rescan"),
                ("PATCH", "api/v1/presets/\(firstPreset.slug)"),
                ("POST", "api/v1/playlists"),
                ("PATCH", "api/v1/playlists/\(createdPlaylist.id)"),
                ("DELETE", "api/v1/playlists/\(createdPlaylist.id)"),
                ("GET", "api/v1/audio/sources"),
                ("PUT", "api/v1/audio/source"),
                ("PATCH", "api/v1/audio/settings"),
                ("GET", "api/v1/video/displays"),
                ("PATCH", "api/v1/video/local"),
                ("PATCH", "api/v1/video/ndi")
            ]
            for (method, path) in removedRoutes {
                var req = URLRequest(url: harness.baseURL.appendingPathComponent(path))
                req.httpMethod = method
                let (_, resp) = try await URLSession.shared.data(for: req)
                #expect(
                    (resp as? HTTPURLResponse)?.statusCode == 404,
                    "Expected 404 for removed route \(method) /\(path)"
                )
            }
        }
    }

    @Test func webSocketDeliversSnapshotPongEventsStateSyncAndTelemetry() async throws {
        try await withHarness { harness in
            let client = harness.makeClient()
            let allPresets = try await client.listPresets()
            let firstPreset = try #require(allPresets.items.first)
            let playlist = try #require(
                harness.controller.createPlaylist(name: "WS Set", presetIds: [firstPreset.id])
            )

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
            harness.controller.toggleFavorite(id: firstPreset.id)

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

    @Test func webSocketRejectsQueryTokenAndRequiresBearerHeader() async throws {
        let token = "secret-test-token"
        try await withHarness(seedPresets: false, authProvider: StubTokenAuthProvider(validToken: token)) { harness in
            // 1. Plain HTTP fallback with ?token= must return 401
            let queryHTTPURL = URL(string: "\(harness.baseURL.absoluteString)/api/v1/ws?token=\(token)")!
            let (_, httpResp) = try await URLSession.shared.data(from: queryHTTPURL)
            #expect((httpResp as? HTTPURLResponse)?.statusCode == 401)

            // 2. WebSocket upgrade using ?token= without Bearer header must fail with 401
            let queryWSURL = URL(string: "ws://127.0.0.1:\(harness.baseURL.port!)/api/v1/ws?token=\(token)")!
            let rejectedTask = URLSession.shared.webSocketTask(with: queryWSURL)
            rejectedTask.resume()
            defer { rejectedTask.cancel(with: .normalClosure, reason: nil) }
            do {
                _ = try await rejectedTask.receive()
                Issue.record("Expected WebSocket upgrade with ?token= to be rejected")
            } catch {
                // Expected rejection
            }

            // 3. WebSocket upgrade with Authorization: Bearer header succeeds
            let client = harness.makeClient(token: token)
            let wsTask = try client.makeWebSocketTask()
            wsTask.resume()
            defer { wsTask.cancel(with: .normalClosure, reason: nil) }
            let message = try await wsTask.receive()
            guard case .string(let text) = message else {
                Issue.record("Expected text state.snapshot frame")
                return
            }
            let evt = try AcidScopeJSONCodec.makeDecoder().decode(WebSocketEvent.self, from: Data(text.utf8))
            if case .stateSnapshot(let snapshot) = evt {
                #expect(snapshot.serverId == harness.controller.serverId)
            } else {
                Issue.record("Expected stateSnapshot, got \(evt)")
            }
        }
    }
}
