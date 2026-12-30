import AcidScopeProtocol
import Foundation
import Observation

extension AudioLevels {
    static let zero = AudioLevels(
        rmsL: 0,
        rmsR: 0,
        peakL: 0,
        peakR: 0,
        bass: 0,
        mid: 0,
        treble: 0,
        isSilent: true
    )
}

extension AppStateSnapshot {
    /// Pure reducer applying a WebSocket event to produce an updated snapshot.
    func applying(_ event: WebSocketEvent) -> AppStateSnapshot {
        switch event {
        case .stateSnapshot(let newSnapshot):
            return newSnapshot
        case .presetChanged(let payload):
            return AppStateSnapshot(
                serverId: serverId,
                serverName: serverName,
                updatedAt: Date(),
                playback: playback,
                currentPreset: payload.currentPreset,
                historyIndex: payload.historyIndex,
                presetCount: presetCount,
                activePlaylistId: activePlaylistId,
                activePlaylistSlug: activePlaylistSlug,
                activePlaylistName: activePlaylistName,
                audio: audio,
                video: video,
                metrics: metrics
            )
        case .playbackUpdated(let updatedPlayback):
            return AppStateSnapshot(
                serverId: serverId,
                serverName: serverName,
                updatedAt: Date(),
                playback: updatedPlayback,
                currentPreset: currentPreset,
                historyIndex: historyIndex,
                presetCount: presetCount,
                activePlaylistId: activePlaylistId,
                activePlaylistSlug: activePlaylistSlug,
                activePlaylistName: activePlaylistName,
                audio: audio,
                video: video,
                metrics: metrics
            )
        case .audioUpdated(let updatedAudio):
            return AppStateSnapshot(
                serverId: serverId,
                serverName: serverName,
                updatedAt: Date(),
                playback: playback,
                currentPreset: currentPreset,
                historyIndex: historyIndex,
                presetCount: presetCount,
                activePlaylistId: activePlaylistId,
                activePlaylistSlug: activePlaylistSlug,
                activePlaylistName: activePlaylistName,
                audio: updatedAudio,
                video: video,
                metrics: metrics
            )
        case .videoUpdated(let updatedVideo):
            return AppStateSnapshot(
                serverId: serverId,
                serverName: serverName,
                updatedAt: Date(),
                playback: playback,
                currentPreset: currentPreset,
                historyIndex: historyIndex,
                presetCount: presetCount,
                activePlaylistId: activePlaylistId,
                activePlaylistSlug: activePlaylistSlug,
                activePlaylistName: activePlaylistName,
                audio: audio,
                video: updatedVideo,
                metrics: metrics
            )
        case .metricsUpdated(let updatedMetrics):
            return AppStateSnapshot(
                serverId: serverId,
                serverName: serverName,
                updatedAt: Date(),
                playback: playback,
                currentPreset: currentPreset,
                historyIndex: historyIndex,
                presetCount: presetCount,
                activePlaylistId: activePlaylistId,
                activePlaylistSlug: activePlaylistSlug,
                activePlaylistName: activePlaylistName,
                audio: audio,
                video: video,
                metrics: updatedMetrics
            )
        case .playlistsUpdated, .audioSourcesChanged, .audioLevels, .pong:
            return self
        }
    }
}

enum ConnectionStatus: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case unauthorized
    case failed(String)

    var label: String {
        switch self {
        case .disconnected: return "Offline"
        case .connecting: return "Connecting…"
        case .connected: return "Live"
        case .reconnecting(let attempt): return "Reconnecting (\(attempt))…"
        case .unauthorized: return "Re-pair Required"
        case .failed(let message): return message
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

enum RemoteActionError: LocalizedError, Sendable {
    case noActiveHost
    case missingToken
    case invalidEndpoint

    var errorDescription: String? {
        switch self {
        case .noActiveHost:
            return "No Mac is currently paired."
        case .missingToken:
            return "Missing authentication token. Please re-pair this Mac."
        case .invalidEndpoint:
            return "The paired Mac address is invalid."
        }
    }
}

@MainActor
@Observable
final class RemoteConnectionManager {
    let hostStore: PairedHostStore
    let settings: RemoteSettingsStore
    let haptics: HapticsEngine

    private let urlSession: URLSession
    private let snapshotSession: URLSession
    private let decoder = AcidScopeJSONCodec.makeDecoder()
    private let encoder = AcidScopeJSONCodec.makeEncoder()

    private(set) var connectionStatus: ConnectionStatus = .disconnected
    private(set) var snapshot: AppStateSnapshot?
    private(set) var audioLevels: AudioLevels = .zero
    private(set) var audioSources: AudioSourcesResponse?
    private(set) var playlists: [PresetPlaylist] = []
    private(set) var tags: [TagSummary] = []
    private(set) var previewImageData: Data?
    private(set) var previewIdle: Bool = false
    var lastError: String?
    private(set) var isBusyAction: Bool = false

    private var connectionTask: Task<Void, Never>?
    private var snapshotTask: Task<Void, Never>?
    private var connectionGeneration: Int = 0
    private var isSceneActive: Bool = true
    private var isRemoteDeckVisible: Bool = true

    private static let backoffSeconds: [Double] = [1, 2, 4, 8, 15]

    init(
        hostStore: PairedHostStore,
        settings: RemoteSettingsStore,
        haptics: HapticsEngine,
        urlSession: URLSession = .shared,
        snapshotSession: URLSession? = nil
    ) {
        self.hostStore = hostStore
        self.settings = settings
        self.haptics = haptics
        self.urlSession = urlSession
        if let snapshotSession {
            self.snapshotSession = snapshotSession
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 3.0
            config.timeoutIntervalForResource = 3.0
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            self.snapshotSession = URLSession(configuration: config)
        }
    }

    // MARK: - Client Builders

    private func makeClient(for host: PairedHost, token: String?, session: URLSession? = nil) throws -> AcidScopeAPIClient {
        guard let baseURL = host.baseURL else {
            throw RemoteActionError.invalidEndpoint
        }
        return AcidScopeAPIClient(
            baseURL: baseURL,
            bearerToken: token,
            session: session ?? urlSession
        )
    }

    private func activeClient(session: URLSession? = nil) throws -> AcidScopeAPIClient {
        guard let host = hostStore.activeHost else {
            throw RemoteActionError.noActiveHost
        }
        guard let token = hostStore.token(forServerId: host.id), !token.isEmpty else {
            connectionStatus = .unauthorized
            throw RemoteActionError.missingToken
        }
        return try makeClient(for: host, token: token, session: session)
    }

    // MARK: - Lifecycle

    func setSceneActive(_ active: Bool) {
        guard isSceneActive != active else { return }
        isSceneActive = active
        if active {
            if hostStore.activeHost != nil && connectionStatus != .unauthorized {
                connectToActiveHost()
            }
            restartSnapshotLoopIfNeeded()
        } else {
            stopConnectionLoop(resetStatus: false)
            stopSnapshotLoop()
        }
    }

    func setRemoteDeckVisible(_ visible: Bool) {
        guard isRemoteDeckVisible != visible else { return }
        isRemoteDeckVisible = visible
        restartSnapshotLoopIfNeeded()
    }

    func updatePreviewPollingSettings() {
        restartSnapshotLoopIfNeeded()
    }

    func connectToActiveHost() {
        stopConnectionLoop(resetStatus: false)
        stopSnapshotLoop()

        guard let host = hostStore.activeHost else {
            snapshot = nil
            audioLevels = .zero
            audioSources = nil
            playlists = []
            tags = []
            previewImageData = nil
            previewIdle = false
            connectionStatus = .disconnected
            return
        }

        guard let token = hostStore.token(forServerId: host.id), !token.isEmpty else {
            connectionStatus = .unauthorized
            audioLevels = .zero
            return
        }

        guard isSceneActive else {
            return
        }

        lastError = nil
        connectionGeneration += 1
        let gen = connectionGeneration

        connectionTask = Task { [weak self] in
            await self?.runConnectionLoop(for: host, token: token, generation: gen)
        }
    }

    func switchHost(to hostId: String) {
        hostStore.selectHost(id: hostId)
        snapshot = nil
        audioLevels = .zero
        audioSources = nil
        playlists = []
        tags = []
        previewImageData = nil
        previewIdle = false
        lastError = nil
        connectToActiveHost()
    }

    func disconnect() {
        stopConnectionLoop(resetStatus: true)
        stopSnapshotLoop()
        audioLevels = .zero
    }

    func handleEndpointResolved(_ discovered: DiscoveredHost) {
        guard let serverId = discovered.serverId,
              let resolvedHost = discovered.resolvedHost,
              let resolvedPort = discovered.resolvedPort else {
            return
        }

        let changed = hostStore.updateEndpointIfKnown(
            serverId: serverId,
            host: resolvedHost,
            port: resolvedPort,
            serverName: discovered.serviceName
        )

        if changed && hostStore.activeHostId == serverId && !connectionStatus.isConnected && connectionStatus != .unauthorized {
            connectToActiveHost()
        }
    }

    private func stopConnectionLoop(resetStatus: Bool) {
        connectionGeneration += 1
        connectionTask?.cancel()
        connectionTask = nil
        if resetStatus {
            connectionStatus = .disconnected
        }
    }

    private func stopSnapshotLoop() {
        snapshotTask?.cancel()
        snapshotTask = nil
    }

    private func restartSnapshotLoopIfNeeded() {
        stopSnapshotLoop()
        guard isSceneActive,
              isRemoteDeckVisible,
              settings.previewEnabled,
              connectionStatus == .connected,
              hostStore.activeHost != nil else {
            return
        }

        let interval = settings.previewRefreshRate.intervalSeconds
        snapshotTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                await self.refreshSnapshotNow()
                do {
                    try await Task.sleep(for: .seconds(interval))
                } catch {
                    break
                }
            }
        }
    }

    // MARK: - WebSocket Loop

    private func runConnectionLoop(for host: PairedHost, token: String, generation: Int) async {
        var attempt = 0

        while !Task.isCancelled && connectionGeneration == generation {
            guard let currentHost = hostStore.activeHost, currentHost.id == host.id else {
                return
            }

            connectionStatus = attempt == 0 ? .connecting : .reconnecting(attempt: attempt)

            let client: AcidScopeAPIClient
            do {
                client = try makeClient(for: currentHost, token: token)
            } catch {
                connectionStatus = .failed(error.localizedDescription)
                return
            }

            let wsTask: URLSessionWebSocketTask
            do {
                wsTask = try client.makeWebSocketTask()
            } catch {
                connectionStatus = .failed(error.localizedDescription)
                return
            }

            wsTask.resume()

            do {
                let subscribeCmd = WebSocketCommand.subscribe(channels: [.state, .audioLevels, .metrics])
                let subscribeData = try encoder.encode(subscribeCmd)
                if let subscribeText = String(data: subscribeData, encoding: .utf8) {
                    try await wsTask.send(.string(subscribeText))
                }

                // Wait for the first frame to verify the upgrade succeeded
                let firstMessage = try await wsTask.receive()
                guard connectionGeneration == generation else {
                    wsTask.cancel(with: .goingAway, reason: nil)
                    return
                }

                attempt = 0
                connectionStatus = .connected
                lastError = nil
                hostStore.markConnected(serverId: currentHost.id)
                handleWebSocketMessage(firstMessage)
                restartSnapshotLoopIfNeeded()

                Task { [weak self] in
                    await self?.refreshMetadata()
                }

                let pingTask = Task { [weak self] in
                    while !Task.isCancelled {
                        do {
                            try await Task.sleep(for: .seconds(20))
                        } catch {
                            break
                        }
                        guard let self else { break }
                        let ts = Int64(Date().timeIntervalSince1970)
                        if let data = try? self.encoder.encode(WebSocketCommand.ping(ts: ts)),
                           let text = String(data: data, encoding: .utf8) {
                            do {
                                try await wsTask.send(.string(text))
                            } catch {
                                break
                            }
                        }
                    }
                }

                defer {
                    pingTask.cancel()
                    wsTask.cancel(with: .goingAway, reason: nil)
                }

                while !Task.isCancelled && connectionGeneration == generation {
                    let message = try await wsTask.receive()
                    handleWebSocketMessage(message)
                }
                return
            } catch {
                wsTask.cancel(with: .goingAway, reason: nil)
                guard !Task.isCancelled && connectionGeneration == generation else {
                    return
                }

                stopSnapshotLoop()
                audioLevels = .zero

                if (wsTask.response as? HTTPURLResponse)?.statusCode == 401 {
                    connectionStatus = .unauthorized
                    lastError = "Authentication token was revoked. Please re-pair this Mac."
                    return
                }

                // Fallback auth check when URLSessionWebSocketTask does not populate HTTP 401 response
                do {
                    _ = try await client.getState()
                } catch AcidScopeClientError.unauthorized {
                    guard connectionGeneration == generation else { return }
                    connectionStatus = .unauthorized
                    lastError = "Authentication token was revoked. Please re-pair this Mac."
                    return
                } catch {
                    // Network error — proceed to backoff retry
                }

                attempt += 1
                let delay = Self.backoffSeconds[min(attempt - 1, Self.backoffSeconds.count - 1)]
                connectionStatus = .reconnecting(attempt: attempt)
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
            }
        }
    }

    private func handleWebSocketMessage(_ message: URLSessionWebSocketTask.Message) {
        let data: Data?
        switch message {
        case .string(let text):
            data = text.data(using: .utf8)
        case .data(let raw):
            data = raw
        @unknown default:
            data = nil
        }

        guard let data,
              let event = try? decoder.decode(WebSocketEvent.self, from: data) else {
            return
        }

        applyWebSocketEvent(event)
    }

    func applyWebSocketEvent(_ event: WebSocketEvent) {
        switch event {
        case .stateSnapshot(let newSnapshot):
            snapshot = newSnapshot
            hostStore.updateServerName(serverId: newSnapshot.serverId, name: newSnapshot.serverName)
            if newSnapshot.audio.isSilent {
                audioLevels = .zero
            }
        case .playlistsUpdated(let updated):
            playlists = updated
        case .audioSourcesChanged(let sources):
            audioSources = sources
        case .audioLevels(let levels):
            audioLevels = levels
        case .pong:
            break
        case .presetChanged, .playbackUpdated, .audioUpdated, .videoUpdated, .metricsUpdated:
            if let current = snapshot {
                snapshot = current.applying(event)
            }
        }
    }

    // MARK: - Pairing & Discovery Health Check

    func probeHealth(baseURL: URL) async throws -> HealthResponse {
        let client = AcidScopeAPIClient(baseURL: baseURL, bearerToken: nil, session: urlSession)
        return try await client.health()
    }

    @discardableResult
    func pair(
        baseURL: URL,
        pin: String,
        clientName: String,
        isManual: Bool
    ) async throws -> PairedHost {
        let cleanedPin = pin.filter(\.isNumber)
        let trimmedName = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
        let client = AcidScopeAPIClient(baseURL: baseURL, bearerToken: nil, session: urlSession)
        let response = try await client.pair(
            PairingRequest(
                pin: cleanedPin,
                clientName: trimmedName.isEmpty ? "AcidScope iOS" : String(trimmedName.prefix(128)),
                clientType: .ios
            )
        )

        let scheme = baseURL.scheme?.lowercased() ?? "http"
        let hostString = baseURL.host ?? "127.0.0.1"
        let port = UInt16(baseURL.port ?? Int(AcidScopeBonjourConstants.defaultPort))

        let paired = PairedHost(
            id: response.serverId,
            serverName: response.serverName,
            scheme: scheme,
            host: hostString,
            port: port,
            clientId: response.clientId,
            pairedAt: Date(),
            lastConnectedAt: Date(),
            isManual: isManual
        )

        try hostStore.upsertHost(paired, token: response.token)
        haptics.success()
        lastError = nil
        connectToActiveHost()
        return paired
    }

    // MARK: - REST Queries & Actions

    func refreshAll() async {
        do {
            let client = try activeClient()
            let newState = try await client.getState()
            snapshot = newState
            hostStore.updateServerName(serverId: newState.serverId, name: newState.serverName)
            await refreshMetadata()
            lastError = nil
        } catch {
            handleActionError(error)
        }
    }

    private func refreshMetadata() async {
        guard let client = try? activeClient() else { return }
        async let fetchedPlaylists = client.listPlaylists()
        async let fetchedTags = client.listTags()
        if let pls = try? await fetchedPlaylists {
            playlists = pls
        }
        if let tgs = try? await fetchedTags {
            tags = tgs
        }
    }

    func startVisualizer(local: Bool? = nil, ndi: Bool? = nil) async {
        haptics.tap()
        await performSnapshotAction { client in
            try await client.startVisualizer(VisualizerLifecycleRequest(local: local, ndi: ndi))
        }
    }

    func stopVisualizer(local: Bool? = nil, ndi: Bool? = nil) async {
        haptics.tap()
        await performSnapshotAction { client in
            try await client.stopVisualizer(VisualizerLifecycleRequest(local: local, ndi: ndi))
        }
    }

    func nextPreset(transition: TransitionType = .soft) async {
        transition == .hard ? haptics.hardAction() : haptics.tap()
        await performSnapshotAction { client in
            try await client.nextPreset(PresetStepRequest(transition: transition))
        }
    }

    func previousPreset(transition: TransitionType = .soft) async {
        transition == .hard ? haptics.hardAction() : haptics.tap()
        await performSnapshotAction { client in
            try await client.previousPreset(PresetStepRequest(transition: transition))
        }
    }

    func randomPreset(
        favoritesOnly: Bool? = nil,
        playlistId: String? = nil,
        tag: String? = nil,
        transition: TransitionType = .soft
    ) async {
        transition == .hard ? haptics.hardAction() : haptics.tap()
        await performSnapshotAction { client in
            try await client.randomPreset(
                PresetRandomRequest(
                    favoritesOnly: favoritesOnly,
                    playlistId: playlistId,
                    tag: tag,
                    transition: transition
                )
            )
        }
    }

    func selectPreset(id: String, transition: TransitionType = .soft) async {
        transition == .hard ? haptics.hardAction() : haptics.tap()
        await performSnapshotAction { client in
            try await client.selectPreset(PresetSelectRequest(presetId: id, transition: transition))
        }
    }

    func listPresets(
        query: String? = nil,
        favoritesOnly: Bool? = nil,
        tag: String? = nil,
        playlistId: String? = nil,
        limit: Int = 100,
        offset: Int = 0
    ) async throws -> PresetListResponse {
        let client = try activeClient()
        do {
            return try await client.listPresets(
                query: query,
                favoritesOnly: favoritesOnly,
                tag: tag,
                playlistId: playlistId,
                limit: limit,
                offset: offset
            )
        } catch {
            handleActionError(error)
            throw error
        }
    }

    func setActivePlaylist(id: String?) async {
        haptics.tap()
        await performSnapshotAction { client in
            try await client.setActivePlaylist(ActivePlaylistSelectRequest(playlistId: id))
        }
    }

    func patchPlayback(_ request: PlaybackPatchRequest) async {
        do {
            let client = try activeClient()
            let updated = try await client.patchPlayback(request)
            if let current = snapshot {
                snapshot = current.applying(.playbackUpdated(updated))
            }
            lastError = nil
        } catch {
            handleActionError(error)
        }
    }

    func setAudioMuted(_ muted: Bool) async {
        haptics.tap()
        do {
            let client = try activeClient()
            let updated = try await client.setAudioMuted(AudioMuteRequest(isMuted: muted))
            if let current = snapshot {
                snapshot = current.applying(.audioUpdated(updated))
            }
            if updated.settings.isMuted {
                audioLevels = .zero
            }
            lastError = nil
        } catch {
            handleActionError(error)
        }
    }

    func refreshSnapshotNow() async {
        guard let client = try? activeClient(session: snapshotSession) else {
            return
        }
        do {
            let data = try await client.fetchSnapshotJPEG(width: 640)
            previewImageData = data
            previewIdle = false
        } catch AcidScopeClientError.httpError(let statusCode, _) where statusCode == 503 {
            previewIdle = true
        } catch AcidScopeClientError.unauthorized {
            connectionStatus = .unauthorized
            lastError = "Authentication token was revoked. Please re-pair this Mac."
            stopSnapshotLoop()
            stopConnectionLoop(resetStatus: false)
        } catch {
            // Transient snapshot timeout should not spam error banners
        }
    }

    // MARK: - Helpers

    private func performSnapshotAction(
        _ operation: (AcidScopeAPIClient) async throws -> AppStateSnapshot
    ) async {
        isBusyAction = true
        defer { isBusyAction = false }

        do {
            let client = try activeClient()
            let newState = try await operation(client)
            snapshot = newState
            lastError = nil
        } catch {
            handleActionError(error)
        }
    }

    private func handleActionError(_ error: Error) {
        if let clientError = error as? AcidScopeClientError {
            switch clientError {
            case .unauthorized:
                connectionStatus = .unauthorized
                lastError = "Authentication token was revoked. Please re-pair this Mac."
                stopSnapshotLoop()
                stopConnectionLoop(resetStatus: false)
            case .notFound(let response):
                lastError = response?.message ?? response?.error ?? "Item not found on Mac."
            case .rateLimited(let response):
                lastError = response?.message ?? response?.error ?? "Too many requests. Please wait."
            case .httpError(let status, let response):
                lastError = response?.message ?? response?.error ?? "Server error (\(status))."
            case .invalidResponse:
                lastError = "Received an invalid response from Mac."
            case .invalidURL:
                lastError = "Invalid Mac URL."
            case .decodingFailed(let detail):
                lastError = "Could not decode server response: \(detail)"
            }
        } else {
            lastError = error.localizedDescription
        }
        haptics.error()
    }
}
