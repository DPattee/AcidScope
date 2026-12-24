import AcidScopeProtocol
import Foundation
import Testing
@testable import AcidScopeiOS

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var _handler: Handler?

    static var handler: Handler? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func readBodyData(from request: URLRequest) -> Data? {
    if let body = request.httpBody {
        return body
    }
    guard let stream = request.httpBodyStream else {
        return nil
    }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    return data
}

struct ManualHostParserTests {
    @Test func parsesIPv4WithDefaultPort() {
        let parsed = ManualHostParser.parse("192.168.1.42")
        #expect(parsed?.scheme == "http")
        #expect(parsed?.host == "192.168.1.42")
        #expect(parsed?.port == AcidScopeBonjourConstants.defaultPort)
        #expect(parsed?.baseURL?.absoluteString == "http://192.168.1.42:8765")
    }

    @Test func parsesIPv4WithExplicitPort() {
        let parsed = ManualHostParser.parse("10.0.0.5:9000")
        #expect(parsed?.scheme == "http")
        #expect(parsed?.host == "10.0.0.5")
        #expect(parsed?.port == 9000)
        #expect(parsed?.displayAddress == "10.0.0.5:9000")
    }

    @Test func parsesHostnamesAndURLs() {
        let magicDNS = ManualHostParser.parse("studio-mac.tail1234.ts.net")
        #expect(magicDNS?.scheme == "http")
        #expect(magicDNS?.host == "studio-mac.tail1234.ts.net")
        #expect(magicDNS?.port == 8765)

        let withScheme = ManualHostParser.parse("http://studio-mac.local:8765/")
        #expect(withScheme?.scheme == "http")
        #expect(withScheme?.host == "studio-mac.local")
        #expect(withScheme?.port == 8765)

        let https = ManualHostParser.parse("https://mac.example.com:8443")
        #expect(https?.scheme == "https")
        #expect(https?.host == "mac.example.com")
        #expect(https?.port == 8443)
    }

    @Test func parsesBracketedIPv6() {
        let parsed = ManualHostParser.parse("[::1]:8765")
        #expect(parsed?.scheme == "http")
        #expect(parsed?.host == "::1")
        #expect(parsed?.port == 8765)
        #expect(parsed?.displayAddress == "[::1]:8765")
    }

    @Test func rejectsInvalidInputs() {
        #expect(ManualHostParser.parse("") == nil)
        #expect(ManualHostParser.parse("   ") == nil)
        #expect(ManualHostParser.parse("192.168.1.42:0") == nil)
        #expect(ManualHostParser.parse("192.168.1.42:70000") == nil)
        #expect(ManualHostParser.parse("ftp://192.168.1.42:8765") == nil)
    }
}

@MainActor
struct PairedHostStoreTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "com.acidscope.ios.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    @Test func storesMetadataInDefaultsAndTokenInKeychainOnly() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tokenStore = InMemoryTokenStore()
        let store = PairedHostStore(userDefaults: defaults, tokenStore: tokenStore)

        let secretToken = "super-secret-bearer-token-123"
        let host = PairedHost(
            id: "srv-1",
            serverName: "Studio Mac",
            host: "192.168.1.10",
            port: 8765,
            clientId: "cli-1"
        )
        try store.upsertHost(host, token: secretToken)

        #expect(store.activeHost?.id == "srv-1")
        #expect(store.token(forServerId: "srv-1") == secretToken)

        // Verify token is never persisted in UserDefaults
        let rawDefaults = defaults.dictionaryRepresentation()
        for value in rawDefaults.values {
            if let data = value as? Data, let text = String(data: data, encoding: .utf8) {
                #expect(!text.contains(secretToken))
            } else if let text = value as? String {
                #expect(!text.contains(secretToken))
            }
        }

        // Simulate app relaunch with a new PairedHostStore instance
        let reloaded = PairedHostStore(userDefaults: defaults, tokenStore: tokenStore)
        #expect(reloaded.hosts.count == 1)
        #expect(reloaded.activeHostId == "srv-1")
        #expect(reloaded.token(forServerId: "srv-1") == secretToken)
    }

    @Test func upsertUpdatesInPlaceSwitchingAndRemovalPromoteNextHost() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tokenStore = InMemoryTokenStore()
        let store = PairedHostStore(userDefaults: defaults, tokenStore: tokenStore)

        let host1 = PairedHost(id: "srv-1", serverName: "Mac A", host: "10.0.0.1", clientId: "c1")
        let host2 = PairedHost(id: "srv-2", serverName: "Mac B", host: "10.0.0.2", clientId: "c2")

        try store.upsertHost(host1, token: "tok-1")
        try store.upsertHost(host2, token: "tok-2")
        #expect(store.hosts.count == 2)
        #expect(store.activeHostId == "srv-2")

        // Re-pairing srv-1 updates without duplicating
        let updatedHost1 = PairedHost(id: "srv-1", serverName: "Mac A Renamed", host: "10.0.0.99", port: 9001, clientId: "c1-new")
        try store.upsertHost(updatedHost1, token: "tok-1-new")
        #expect(store.hosts.count == 2)
        #expect(store.activeHost?.serverName == "Mac A Renamed")
        #expect(store.token(forServerId: "srv-1") == "tok-1-new")

        // Switching
        store.selectHost(id: "srv-2")
        #expect(store.activeHostId == "srv-2")

        // Removing active promotes remaining host and deletes Keychain token
        store.removeHost(id: "srv-2")
        #expect(store.hosts.count == 1)
        #expect(store.activeHostId == "srv-1")
        #expect(store.token(forServerId: "srv-2") == nil)
    }

    @Test func updateEndpointIfKnownRefreshesPairedHost() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PairedHostStore(userDefaults: defaults, tokenStore: InMemoryTokenStore())
        try store.upsertHost(PairedHost(id: "srv-1", serverName: "Old Name", host: "192.168.1.5", port: 8765, clientId: "c1"), token: "t1")

        let changed = store.updateEndpointIfKnown(serverId: "srv-1", host: "192.168.1.42", port: 8766, serverName: "New Name")
        #expect(changed == true)
        #expect(store.activeHost?.host == "192.168.1.42")
        #expect(store.activeHost?.port == 8766)
        #expect(store.activeHost?.serverName == "New Name")

        let unknown = store.updateEndpointIfKnown(serverId: "other", host: "192.168.1.99", port: 8765)
        #expect(unknown == false)
    }
}

struct AppStateReducerTests {
    private func makeBaseSnapshot() -> AppStateSnapshot {
        AppStateSnapshot(
            serverId: "srv-1",
            serverName: "Studio Mac",
            updatedAt: Date(timeIntervalSince1970: 1_734_738_000),
            playback: PlaybackState(isPaused: false, isPresetLocked: false),
            currentPreset: PresetInfo(id: "p1", title: "Preset One", author: "Author", folder: "Root", fileName: "One.milk"),
            historyIndex: 0,
            presetCount: 15,
            audio: AudioState(activeSource: ActiveAudioSource(type: .systemTap, displayName: "System Audio")),
            video: VideoState(local: LocalVideoState(enabled: true), ndi: NDIVideoState(enabled: false)),
            metrics: RenderMetrics(renderFps: 60, gpuFrameMs: 4.5, ndiReceiverCount: 0, droppedFrames: 0)
        )
    }

    @Test func appliesStateMutatingEvents() {
        let base = makeBaseSnapshot()

        let preset2 = PresetInfo(id: "p2", title: "Preset Two", author: "Author", folder: "Root", fileName: "Two.milk")
        let afterPreset = base.applying(.presetChanged(PresetChangedPayload(currentPreset: preset2, historyIndex: 1, transition: .hard)))
        #expect(afterPreset.currentPreset?.id == "p2")
        #expect(afterPreset.historyIndex == 1)

        let updatedPlayback = PlaybackState(isPaused: true, isPresetLocked: true, beatSensitivity: 2.0)
        let afterPlayback = afterPreset.applying(.playbackUpdated(updatedPlayback))
        #expect(afterPlayback.playback == updatedPlayback)

        let updatedAudio = AudioState(activeSource: ActiveAudioSource(type: .ndi, displayName: "NDI Feed"), settings: AudioSettings(isMuted: true))
        let afterAudio = afterPlayback.applying(.audioUpdated(updatedAudio))
        #expect(afterAudio.audio == updatedAudio)

        let updatedVideo = VideoState(local: LocalVideoState(enabled: false), ndi: NDIVideoState(enabled: true, receiverCount: 2))
        let afterVideo = afterAudio.applying(.videoUpdated(updatedVideo))
        #expect(afterVideo.video == updatedVideo)

        let updatedMetrics = RenderMetrics(renderFps: 59.9, gpuFrameMs: 6.1, ndiReceiverCount: 2, droppedFrames: 1)
        let afterMetrics = afterVideo.applying(.metricsUpdated(updatedMetrics))
        #expect(afterMetrics.metrics == updatedMetrics)

        let replacement = makeBaseSnapshot()
        let afterSnapshot = afterMetrics.applying(.stateSnapshot(replacement))
        #expect(afterSnapshot == replacement)
    }

    @Test func leavesSnapshotUnchangedForOutOfBandEvents() {
        let base = makeBaseSnapshot()
        #expect(base.applying(.audioLevels(AudioLevels(rmsL: 0.5, rmsR: 0.5, peakL: 0.8, peakR: 0.8, bass: 0.6, mid: 0.4, treble: 0.2, isSilent: false))) == base)
        #expect(base.applying(.pong(12345)) == base)
        #expect(base.applying(.playlistsUpdated([])) == base)
        #expect(base.applying(.audioSourcesChanged(AudioSourcesResponse(systemTapAvailable: true, permissionStatus: .granted, runningApps: [], inputDevices: [], ndiSources: []))) == base)
    }
}

@MainActor
@Suite(.serialized)
struct RemoteConnectionManagerTests {
    private func makeManager() -> (RemoteConnectionManager, PairedHostStore, String, UserDefaults) {
        let suite = "com.acidscope.ios.manager.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let settings = RemoteSettingsStore(userDefaults: defaults)
        let hostStore = PairedHostStore(userDefaults: defaults, tokenStore: InMemoryTokenStore())
        let haptics = HapticsEngine(settings: settings)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        let manager = RemoteConnectionManager(
            hostStore: hostStore,
            settings: settings,
            haptics: haptics,
            urlSession: session,
            snapshotSession: session
        )
        manager.setSceneActive(false)
        return (manager, hostStore, suite, defaults)
    }

    private nonisolated static func makeSnapshot(
        presetId: String = "p1",
        localEnabled: Bool = true,
        ndiEnabled: Bool = false,
        muted: Bool = false,
        activePlaylistId: String? = nil
    ) -> AppStateSnapshot {
        AppStateSnapshot(
            serverId: "srv-1",
            serverName: "Studio Mac",
            updatedAt: Date(timeIntervalSince1970: 1_734_738_000),
            playback: PlaybackState(isPaused: false, isPresetLocked: false),
            currentPreset: PresetInfo(id: presetId, title: "Preset \(presetId)", folder: "Root", fileName: "\(presetId).milk"),
            historyIndex: 0,
            presetCount: 15,
            activePlaylistId: activePlaylistId,
            activePlaylistName: activePlaylistId != nil ? "Club Set" : nil,
            audio: AudioState(
                activeSource: ActiveAudioSource(type: .systemTap, displayName: "System Audio"),
                settings: AudioSettings(isMuted: muted)
            ),
            video: VideoState(
                local: LocalVideoState(enabled: localEnabled),
                ndi: NDIVideoState(enabled: ndiEnabled)
            ),
            metrics: RenderMetrics(renderFps: 60, gpuFrameMs: 3.5, ndiReceiverCount: ndiEnabled ? 1 : 0, droppedFrames: 0)
        )
    }

    private nonisolated static func httpResponse(url: URL, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
    }

    @Test func pairingStoresHostAndKeychainToken() async throws {
        let (manager, hostStore, suite, defaults) = makeManager()
        defer {
            manager.disconnect()
            defaults.removePersistentDomain(forName: suite)
        }

        MockURLProtocol.handler = { req in
            #expect(req.httpMethod == "POST")
            #expect(req.url?.path == "/api/v1/auth/pair")
            let body = try AcidScopeJSONCodec.makeEncoder().encode(
                PairingResponse(clientId: "ios-1", token: "bearer-abc", serverId: "srv-1", serverName: "Studio Mac")
            )
            return (Self.httpResponse(url: req.url!, status: 201), body)
        }

        let paired = try await manager.pair(
            baseURL: URL(string: "http://192.168.1.42:8765")!,
            pin: "482 910",
            clientName: "Test iPhone",
            isManual: false
        )

        #expect(paired.id == "srv-1")
        #expect(hostStore.activeHostId == "srv-1")
        #expect(hostStore.token(forServerId: "srv-1") == "bearer-abc")
    }

    @Test func controlActionsUseBearerAuthAndUpdateSnapshot() async throws {
        let (manager, hostStore, suite, defaults) = makeManager()
        defer {
            manager.disconnect()
            defaults.removePersistentDomain(forName: suite)
        }

        try hostStore.upsertHost(
            PairedHost(id: "srv-1", serverName: "Studio Mac", host: "192.168.1.42", port: 8765, clientId: "ios-1"),
            token: "live-token"
        )

        MockURLProtocol.handler = { req in
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer live-token")
            let enc = AcidScopeJSONCodec.makeEncoder()
            let dec = AcidScopeJSONCodec.makeDecoder()
            switch (req.httpMethod, req.url?.path) {
            case ("POST", "/api/v1/visualizer/start"):
                return (Self.httpResponse(url: req.url!, status: 200), try enc.encode(Self.makeSnapshot(localEnabled: true, ndiEnabled: true)))
            case ("POST", "/api/v1/visualizer/stop"):
                return (Self.httpResponse(url: req.url!, status: 200), try enc.encode(Self.makeSnapshot(localEnabled: false, ndiEnabled: false)))
            case ("POST", "/api/v1/presets/next"):
                return (Self.httpResponse(url: req.url!, status: 200), try enc.encode(Self.makeSnapshot(presetId: "next-p")))
            case ("POST", "/api/v1/presets/previous"):
                return (Self.httpResponse(url: req.url!, status: 200), try enc.encode(Self.makeSnapshot(presetId: "prev-p")))
            case ("POST", "/api/v1/presets/random"):
                return (Self.httpResponse(url: req.url!, status: 200), try enc.encode(Self.makeSnapshot(presetId: "rand-p")))
            case ("POST", "/api/v1/presets/select"):
                if let body = readBodyData(from: req),
                   let parsed = try? dec.decode(PresetSelectRequest.self, from: body) {
                    #expect(parsed.transition == .hard)
                    return (Self.httpResponse(url: req.url!, status: 200), try enc.encode(Self.makeSnapshot(presetId: parsed.presetId)))
                }
                return (Self.httpResponse(url: req.url!, status: 200), try enc.encode(Self.makeSnapshot(presetId: "sel-p")))
            case ("PUT", "/api/v1/playlists/active"):
                return (Self.httpResponse(url: req.url!, status: 200), try enc.encode(Self.makeSnapshot(activePlaylistId: "pl-1")))
            case ("PATCH", "/api/v1/playback"):
                return (Self.httpResponse(url: req.url!, status: 200), try enc.encode(PlaybackState(isPaused: true, isPresetLocked: true)))
            case ("PUT", "/api/v1/audio/mute"):
                return (Self.httpResponse(url: req.url!, status: 200), try enc.encode(Self.makeSnapshot(muted: true).audio))
            default:
                return (Self.httpResponse(url: req.url!, status: 404), Data())
            }
        }

        await manager.startVisualizer(local: true, ndi: true)
        #expect(manager.snapshot?.video.ndi.enabled == true)

        await manager.stopVisualizer()
        #expect(manager.snapshot?.video.local.enabled == false)

        await manager.nextPreset()
        #expect(manager.snapshot?.currentPreset?.id == "next-p")

        await manager.previousPreset()
        #expect(manager.snapshot?.currentPreset?.id == "prev-p")

        await manager.randomPreset()
        #expect(manager.snapshot?.currentPreset?.id == "rand-p")

        await manager.selectPreset(id: "sel-hard", transition: .hard)
        #expect(manager.snapshot?.currentPreset?.id == "sel-hard")

        await manager.setActivePlaylist(id: "pl-1")
        #expect(manager.snapshot?.activePlaylistId == "pl-1")

        await manager.patchPlayback(PlaybackPatchRequest(isPaused: true, isPresetLocked: true))
        #expect(manager.snapshot?.playback.isPaused == true)
        #expect(manager.snapshot?.playback.isPresetLocked == true)

        await manager.setAudioMuted(true)
        #expect(manager.snapshot?.audio.settings.isMuted == true)
        #expect(manager.lastError == nil)
    }

    @Test func unauthorizedMarksConnectionStatusAndStopsErrorNoise() async throws {
        let (manager, hostStore, suite, defaults) = makeManager()
        defer {
            manager.disconnect()
            defaults.removePersistentDomain(forName: suite)
        }

        try hostStore.upsertHost(
            PairedHost(id: "srv-1", serverName: "Studio Mac", host: "192.168.1.42", port: 8765, clientId: "ios-1"),
            token: "revoked-token"
        )

        MockURLProtocol.handler = { req in
            let err = APIErrorResponse(error: "Unauthorized", code: "unauthorized")
            return (Self.httpResponse(url: req.url!, status: 401), try AcidScopeJSONCodec.makeEncoder().encode(err))
        }

        await manager.nextPreset()
        #expect(manager.connectionStatus == .unauthorized)
    }

    @Test func snapshot503SetsPreviewIdleWithoutErrorBanner() async throws {
        let (manager, hostStore, suite, defaults) = makeManager()
        defer {
            manager.disconnect()
            defaults.removePersistentDomain(forName: suite)
        }

        try hostStore.upsertHost(
            PairedHost(id: "srv-1", serverName: "Studio Mac", host: "192.168.1.42", port: 8765, clientId: "ios-1"),
            token: "live-token"
        )

        MockURLProtocol.handler = { req in
            #expect(req.url?.path == "/api/v1/snapshot.jpg")
            let err = APIErrorResponse(error: "No frame", code: "no_frame")
            return (Self.httpResponse(url: req.url!, status: 503), try AcidScopeJSONCodec.makeEncoder().encode(err))
        }

        await manager.refreshSnapshotNow()
        #expect(manager.previewIdle == true)
        #expect(manager.lastError == nil)
    }
}
