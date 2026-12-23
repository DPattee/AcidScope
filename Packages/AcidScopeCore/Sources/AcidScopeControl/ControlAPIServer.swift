import AcidScopeProtocol
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdCore
import HummingbirdWebSocket
import NIOCore
import NIOHTTPTypes
import Synchronization

public enum ControlAPIError: Error, Sendable {
    case notFound(String)
    case conflict(String)
    case badRequest(String)
    case serviceUnavailable(String)
}

/// Decoupled `@Sendable` handler callbacks bridging `ControlAPIServer` to `AcidScopeAppController`.
public struct ControlAPIHandlers: Sendable {
    public var getHealth: @Sendable () async -> HealthResponse
    public var getState: @Sendable () async -> AppStateSnapshot
    public var listPresets: @Sendable (
        _ query: String?,
        _ folder: String?,
        _ favoritesOnly: Bool,
        _ tag: String?,
        _ playlistId: String?,
        _ limit: Int,
        _ offset: Int
    ) async -> PresetListResponse
    public var selectPreset: @Sendable (PresetSelectRequest) async throws -> AppStateSnapshot
    public var nextPreset: @Sendable (TransitionType) async -> AppStateSnapshot
    public var previousPreset: @Sendable (TransitionType) async -> AppStateSnapshot
    public var randomPreset: @Sendable (PresetRandomRequest) async throws -> AppStateSnapshot
    public var patchPreset: @Sendable (String, PresetPatchRequest) async throws -> PresetInfo
    public var rescanPresets: @Sendable () async -> PresetRescanResponse
    public var listPlaylists: @Sendable () async -> [PresetPlaylist]
    public var createPlaylist: @Sendable (PlaylistCreateRequest) async throws -> PresetPlaylist
    public var patchPlaylist: @Sendable (String, PlaylistPatchRequest) async throws -> PresetPlaylist
    public var deletePlaylist: @Sendable (String) async throws -> Void
    public var setActivePlaylist: @Sendable (ActivePlaylistSelectRequest) async throws -> AppStateSnapshot
    public var listTags: @Sendable () async -> [TagSummary]
    public var patchPlayback: @Sendable (PlaybackPatchRequest) async throws -> PlaybackState
    public var listAudioSources: @Sendable () async -> AudioSourcesResponse
    public var selectAudioSource: @Sendable (AudioSourceSelectRequest) async throws -> AudioState
    public var patchAudioSettings: @Sendable (AudioSettingsPatchRequest) async -> AudioState
    public var listDisplays: @Sendable () async -> [DisplayDescriptor]
    public var patchLocalVideo: @Sendable (LocalVideoPatchRequest) async throws -> LocalVideoState
    public var patchNDIVideo: @Sendable (NDIVideoPatchRequest) async -> NDIVideoState
    public var fetchSnapshotJPEG: @Sendable (_ width: Int, _ quality: Int) async -> Data?

    public init(
        getHealth: @escaping @Sendable () async -> HealthResponse,
        getState: @escaping @Sendable () async -> AppStateSnapshot,
        listPresets: @escaping @Sendable (String?, String?, Bool, String?, String?, Int, Int) async -> PresetListResponse,
        selectPreset: @escaping @Sendable (PresetSelectRequest) async throws -> AppStateSnapshot,
        nextPreset: @escaping @Sendable (TransitionType) async -> AppStateSnapshot,
        previousPreset: @escaping @Sendable (TransitionType) async -> AppStateSnapshot,
        randomPreset: @escaping @Sendable (PresetRandomRequest) async throws -> AppStateSnapshot,
        patchPreset: @escaping @Sendable (String, PresetPatchRequest) async throws -> PresetInfo,
        rescanPresets: @escaping @Sendable () async -> PresetRescanResponse,
        listPlaylists: @escaping @Sendable () async -> [PresetPlaylist],
        createPlaylist: @escaping @Sendable (PlaylistCreateRequest) async throws -> PresetPlaylist,
        patchPlaylist: @escaping @Sendable (String, PlaylistPatchRequest) async throws -> PresetPlaylist,
        deletePlaylist: @escaping @Sendable (String) async throws -> Void,
        setActivePlaylist: @escaping @Sendable (ActivePlaylistSelectRequest) async throws -> AppStateSnapshot,
        listTags: @escaping @Sendable () async -> [TagSummary],
        patchPlayback: @escaping @Sendable (PlaybackPatchRequest) async throws -> PlaybackState,
        listAudioSources: @escaping @Sendable () async -> AudioSourcesResponse,
        selectAudioSource: @escaping @Sendable (AudioSourceSelectRequest) async throws -> AudioState,
        patchAudioSettings: @escaping @Sendable (AudioSettingsPatchRequest) async -> AudioState,
        listDisplays: @escaping @Sendable () async -> [DisplayDescriptor],
        patchLocalVideo: @escaping @Sendable (LocalVideoPatchRequest) async throws -> LocalVideoState,
        patchNDIVideo: @escaping @Sendable (NDIVideoPatchRequest) async -> NDIVideoState,
        fetchSnapshotJPEG: @escaping @Sendable (Int, Int) async -> Data?
    ) {
        self.getHealth = getHealth
        self.getState = getState
        self.listPresets = listPresets
        self.selectPreset = selectPreset
        self.nextPreset = nextPreset
        self.previousPreset = previousPreset
        self.randomPreset = randomPreset
        self.patchPreset = patchPreset
        self.rescanPresets = rescanPresets
        self.listPlaylists = listPlaylists
        self.createPlaylist = createPlaylist
        self.patchPlaylist = patchPlaylist
        self.deletePlaylist = deletePlaylist
        self.setActivePlaylist = setActivePlaylist
        self.listTags = listTags
        self.patchPlayback = patchPlayback
        self.listAudioSources = listAudioSources
        self.selectAudioSource = selectAudioSource
        self.patchAudioSettings = patchAudioSettings
        self.listDisplays = listDisplays
        self.patchLocalVideo = patchLocalVideo
        self.patchNDIVideo = patchNDIVideo
        self.fetchSnapshotJPEG = fetchSnapshotJPEG
    }
}

/// Embedded Hummingbird 2 HTTP/1.1 + WebSocket server exposing the `/api/v1/*` contract.
public actor ControlAPIServer {
    public let authProvider: any ControlAuthProvider
    public let webSocketHub: WebSocketHub
    private let handlers: ControlAPIHandlers

    private var serverTask: Task<Void, Never>?
    private var runningPort: UInt16?
    private var runningHost: String?

    public var isRunning: Bool {
        serverTask != nil && runningPort != nil
    }

    public var boundPort: UInt16? {
        runningPort
    }

    public var boundHost: String? {
        runningHost
    }

    public init(
        authProvider: any ControlAuthProvider = LocalDevelopmentAuthProvider(),
        webSocketHub: WebSocketHub,
        handlers: ControlAPIHandlers
    ) {
        self.authProvider = authProvider
        self.webSocketHub = webSocketHub
        self.handlers = handlers
    }

    @discardableResult
    public func start(host: String, port: UInt16) async throws -> UInt16 {
        await stop()

        let router = buildRouter()
        let wsServer = buildWebSocketServer()
        let config = ApplicationConfiguration(
            address: .hostname(host, port: Int(port)),
            serverName: "AcidScope"
        )

        final class StartupGate: Sendable {
            private struct GateState {
                var continuation: CheckedContinuation<UInt16, Error>?
                var result: Result<UInt16, Error>?
            }

            private let state = Mutex<GateState>(GateState())

            func set(_ continuation: CheckedContinuation<UInt16, Error>) {
                let immediateResult = state.withLock { gate -> Result<UInt16, Error>? in
                    if let result = gate.result {
                        return result
                    }
                    gate.continuation = continuation
                    return nil
                }
                if let immediateResult {
                    continuation.resume(with: immediateResult)
                }
            }

            func complete(_ result: Result<UInt16, Error>) {
                let continuation = state.withLock { gate -> CheckedContinuation<UInt16, Error>? in
                    guard gate.result == nil else { return nil }
                    gate.result = result
                    let cont = gate.continuation
                    gate.continuation = nil
                    return cont
                }
                continuation?.resume(with: result)
            }
        }

        let gate = StartupGate()

        let app = Application(
            router: router,
            server: wsServer,
            configuration: config,
            onServerRunning: { channel in
                let actualPort = UInt16(clamping: channel.localAddress?.port ?? Int(port))
                gate.complete(.success(actualPort))
            }
        )

        let task = Task {
            do {
                try await app.runService(gracefulShutdownSignals: [])
                gate.complete(.failure(CancellationError()))
            } catch {
                gate.complete(.failure(error))
            }
        }

        do {
            let actualPort = try await withCheckedThrowingContinuation { continuation in
                gate.set(continuation)
            }
            self.serverTask = task
            self.runningPort = actualPort
            self.runningHost = host
            return actualPort
        } catch {
            task.cancel()
            await task.value
            throw error
        }
    }

    public func stop() async {
        let task = serverTask
        serverTask = nil
        runningPort = nil
        runningHost = nil

        await webSocketHub.closeAll()
        if let task {
            task.cancel()
            await task.value
        }
    }

    // MARK: - WebSocket Server Upgrade

    private func buildWebSocketServer() -> HTTPServerBuilder {
        let authProvider = self.authProvider
        let webSocketHub = self.webSocketHub
        let handlers = self.handlers
        let unauthorizedRegistry = UnauthorizedChannelRegistry()

        let config = HTTP1WebSocketUpgradeChannel.Configuration(
            http1: .init(
                additionalChannelHandlers: [WSUnauthorizedStatusHandler(registry: unauthorizedRegistry)]
            )
        )

        return .http1WebSocketUpgrade(configuration: config) { head, channel, _ in
            let rawPath = Self.pathOnly(from: head.path ?? "/")
            guard rawPath == AcidScopeBonjourConstants.webSocketPath else {
                return .dontUpgrade
            }

            let authenticatedClientId: String?
            if authProvider.authRequired {
                let token = Self.extractBearerToken(from: head.headerFields)
                    ?? Self.extractTokenFromQuery(uri: head.path ?? "")
                guard let token,
                      let client = await authProvider.authenticate(bearerToken: token) else {
                    // HummingbirdWebSocket writes HTTP 400 on declined upgrades; flag this channel
                    // so WSUnauthorizedStatusHandler rewrites the status to HTTP 401.
                    unauthorizedRegistry.mark(ObjectIdentifier(channel))
                    return .dontUpgrade
                }
                authenticatedClientId = client.clientId
            } else {
                authenticatedClientId = nil
            }

            return .upgrade([:]) { inbound, outbound, _ in
                let snapshot = await handlers.getState()
                let handle = await webSocketHub.register(
                    clientId: authenticatedClientId,
                    initialSnapshot: snapshot
                )

                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        for await message in handle.stream {
                            do {
                                try await outbound.write(.text(message))
                            } catch {
                                break
                            }
                        }
                        try? await outbound.close(.goingAway, reason: "Connection closed")
                    }

                    group.addTask {
                        do {
                            for try await message in inbound.messages(maxSize: 64 * 1024) {
                                switch message {
                                case .text(let text):
                                    await webSocketHub.handleIncomingText(text, connectionId: handle.id)
                                case .binary:
                                    break
                                }
                            }
                        } catch {
                            // Client disconnected abruptly
                        }
                    }

                    // Cancel peer task when either stream finishes or disconnects.
                    await group.next()
                    group.cancelAll()
                }

                await webSocketHub.unregister(connectionId: handle.id)
            }
        }
    }

    // MARK: - REST Router

    private func buildRouter() -> Router<BasicRequestContext> {
        let router = Router()
        let handlers = self.handlers
        let authProvider = self.authProvider

        // Health & Auth (only /health and /auth/pair are unauthenticated)
        router.get("/api/v1/health") { _, _ in
            let payload = await handlers.getHealth()
            return Self.jsonResponse(payload, status: .ok)
        }

        router.post("/api/v1/auth/pair") { request, _ in
            let body: PairingRequest
            do {
                body = try await Self.decodeRequiredBody(PairingRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid pairing request body.")
            }

            do {
                let response = try await authProvider.pair(request: body)
                return Self.jsonResponse(response, status: .created)
            } catch let authError as AuthError {
                return Self.mapAuthError(authError)
            } catch {
                return Self.errorResponse(status: .internalServerError, code: "internal_error", message: String(describing: error))
            }
        }

        router.get("/api/v1/auth/clients") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let clients = await authProvider.listClients()
            return Self.jsonResponse(clients, status: .ok)
        }

        router.delete("/api/v1/auth/clients/:id") { request, context in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            guard let id = context.parameters.get("id") else {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Missing client id.")
            }
            let revoked = await authProvider.revokeClient(id: Self.decodePathParameter(id))
            guard revoked else {
                return Self.errorResponse(status: .notFound, code: "not_found", message: "Client not found.")
            }
            return Response(status: .noContent)
        }

        // State
        router.get("/api/v1/state") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let state = await handlers.getState()
            return Self.jsonResponse(state, status: .ok)
        }

        // Presets
        router.get("/api/v1/presets") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let queryItems = Self.parseQueryItems(from: request.uri.string)
            let q = queryItems["q"]
            let folder = queryItems["folder"]
            let favoritesOnly = Self.parseBool(queryItems["favoritesOnly"])
            let tag = queryItems["tag"]
            let playlistId = queryItems["playlistId"]
            let limit = max(1, min(Int(queryItems["limit"] ?? "") ?? 50, 500))
            let offset = max(0, Int(queryItems["offset"] ?? "") ?? 0)
            let result = await handlers.listPresets(q, folder, favoritesOnly, tag, playlistId, limit, offset)
            return Self.jsonResponse(result, status: .ok)
        }

        router.post("/api/v1/presets/select") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let body: PresetSelectRequest
            do {
                body = try await Self.decodeRequiredBody(PresetSelectRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid preset select payload.")
            }
            do {
                let state = try await handlers.selectPreset(body)
                return Self.jsonResponse(state, status: .ok)
            } catch {
                return Self.mapControlError(error)
            }
        }

        router.post("/api/v1/presets/next") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let body: PresetStepRequest?
            do {
                body = try await Self.decodeOptionalBody(PresetStepRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid preset step payload.")
            }
            let state = await handlers.nextPreset(body?.transition ?? .soft)
            return Self.jsonResponse(state, status: .ok)
        }

        router.post("/api/v1/presets/previous") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let body: PresetStepRequest?
            do {
                body = try await Self.decodeOptionalBody(PresetStepRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid preset step payload.")
            }
            let state = await handlers.previousPreset(body?.transition ?? .soft)
            return Self.jsonResponse(state, status: .ok)
        }

        router.post("/api/v1/presets/random") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let body: PresetRandomRequest?
            do {
                body = try await Self.decodeOptionalBody(PresetRandomRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid random preset payload.")
            }
            do {
                let state = try await handlers.randomPreset(body ?? PresetRandomRequest())
                return Self.jsonResponse(state, status: .ok)
            } catch {
                return Self.mapControlError(error)
            }
        }

        router.post("/api/v1/presets/rescan") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let result = await handlers.rescanPresets()
            return Self.jsonResponse(result, status: .ok)
        }

        router.patch("/api/v1/presets/:id") { request, context in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            guard let id = context.parameters.get("id") else {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Missing preset id.")
            }
            let body: PresetPatchRequest
            do {
                body = try await Self.decodeRequiredBody(PresetPatchRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid preset patch payload.")
            }
            do {
                let preset = try await handlers.patchPreset(Self.decodePathParameter(id), body)
                return Self.jsonResponse(preset, status: .ok)
            } catch {
                return Self.mapControlError(error)
            }
        }

        // Playlists & Tags
        router.get("/api/v1/playlists") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let playlists = await handlers.listPlaylists()
            return Self.jsonResponse(playlists, status: .ok)
        }

        router.post("/api/v1/playlists") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let body: PlaylistCreateRequest
            do {
                body = try await Self.decodeRequiredBody(PlaylistCreateRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid playlist create payload.")
            }
            do {
                let created = try await handlers.createPlaylist(body)
                return Self.jsonResponse(created, status: .created)
            } catch {
                return Self.mapControlError(error)
            }
        }

        router.put("/api/v1/playlists/active") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let body: ActivePlaylistSelectRequest
            do {
                body = try await Self.decodeRequiredBody(ActivePlaylistSelectRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid active playlist payload.")
            }
            do {
                let state = try await handlers.setActivePlaylist(body)
                return Self.jsonResponse(state, status: .ok)
            } catch {
                return Self.mapControlError(error)
            }
        }

        router.patch("/api/v1/playlists/:id") { request, context in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            guard let id = context.parameters.get("id") else {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Missing playlist id.")
            }
            let body: PlaylistPatchRequest
            do {
                body = try await Self.decodeRequiredBody(PlaylistPatchRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid playlist patch payload.")
            }
            do {
                let updated = try await handlers.patchPlaylist(Self.decodePathParameter(id), body)
                return Self.jsonResponse(updated, status: .ok)
            } catch {
                return Self.mapControlError(error)
            }
        }

        router.delete("/api/v1/playlists/:id") { request, context in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            guard let id = context.parameters.get("id") else {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Missing playlist id.")
            }
            do {
                try await handlers.deletePlaylist(Self.decodePathParameter(id))
                return Response(status: .noContent)
            } catch {
                return Self.mapControlError(error)
            }
        }

        router.get("/api/v1/tags") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let tags = await handlers.listTags()
            return Self.jsonResponse(tags, status: .ok)
        }

        // Playback
        router.patch("/api/v1/playback") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let body: PlaybackPatchRequest
            do {
                body = try await Self.decodeRequiredBody(PlaybackPatchRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid playback patch payload.")
            }
            do {
                let updated = try await handlers.patchPlayback(body)
                return Self.jsonResponse(updated, status: .ok)
            } catch {
                return Self.mapControlError(error)
            }
        }

        // Audio
        router.get("/api/v1/audio/sources") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let sources = await handlers.listAudioSources()
            return Self.jsonResponse(sources, status: .ok)
        }

        router.put("/api/v1/audio/source") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let body: AudioSourceSelectRequest
            do {
                body = try await Self.decodeRequiredBody(AudioSourceSelectRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid audio source payload.")
            }
            do {
                let state = try await handlers.selectAudioSource(body)
                return Self.jsonResponse(state, status: .ok)
            } catch {
                return Self.mapControlError(error)
            }
        }

        router.patch("/api/v1/audio/settings") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let body: AudioSettingsPatchRequest
            do {
                body = try await Self.decodeRequiredBody(AudioSettingsPatchRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid audio settings payload.")
            }
            let state = await handlers.patchAudioSettings(body)
            return Self.jsonResponse(state, status: .ok)
        }

        // Video
        router.get("/api/v1/video/displays") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let displays = await handlers.listDisplays()
            return Self.jsonResponse(displays, status: .ok)
        }

        router.patch("/api/v1/video/local") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let body: LocalVideoPatchRequest
            do {
                body = try await Self.decodeRequiredBody(LocalVideoPatchRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid local video payload.")
            }
            do {
                let state = try await handlers.patchLocalVideo(body)
                return Self.jsonResponse(state, status: .ok)
            } catch {
                return Self.mapControlError(error)
            }
        }

        router.patch("/api/v1/video/ndi") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let body: NDIVideoPatchRequest
            do {
                body = try await Self.decodeRequiredBody(NDIVideoPatchRequest.self, from: request)
            } catch {
                return Self.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid NDI video payload.")
            }
            let state = await handlers.patchNDIVideo(body)
            return Self.jsonResponse(state, status: .ok)
        }

        // Snapshot JPEG
        router.get("/api/v1/snapshot.jpg") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider) { return denied }
            let queryItems = Self.parseQueryItems(from: request.uri.string)
            let width = max(64, min(Int(queryItems["width"] ?? "") ?? 480, 1920))
            let quality = max(10, min(Int(queryItems["quality"] ?? "") ?? 75, 100))

            guard let jpeg = await handlers.fetchSnapshotJPEG(width, quality) else {
                return Self.errorResponse(
                    status: .serviceUnavailable,
                    code: "no_frame",
                    message: "No rendered frame is available yet."
                )
            }

            var headers = HTTPFields()
            headers[.contentType] = "image/jpeg"
            headers[.cacheControl] = "no-store"
            return Response(
                status: .ok,
                headers: headers,
                body: .init(byteBuffer: ByteBuffer(bytes: jpeg))
            )
        }

        // WebSocket fallback when upgrade was declined (returns 401 when unauthorized)
        router.get("/api/v1/ws") { request, _ in
            if let denied = await Self.requireAuth(request, authProvider: authProvider, allowQueryToken: true) {
                return denied
            }
            return Self.errorResponse(
                status: .upgradeRequired,
                code: "upgrade_required",
                message: "WebSocket upgrade required."
            )
        }

        return router
    }

    // MARK: - Auth & Encoding Helpers

    private static func requireAuth(_ request: Request, authProvider: any ControlAuthProvider, allowQueryToken: Bool = false) async -> Response? {
        guard authProvider.authRequired else { return nil }
        let token = Self.extractBearerToken(from: request.headers)
            ?? (allowQueryToken ? Self.extractTokenFromQuery(uri: request.uri.string) : nil)
        guard let token, await authProvider.authenticate(bearerToken: token) != nil else {
            return errorResponse(
                status: .unauthorized,
                code: "unauthorized",
                message: "Missing or invalid Bearer token."
            )
        }
        return nil
    }

    private static func decodeRequiredBody<T: Decodable>(_ type: T.Type, from request: Request) async throws -> T {
        let buffer = try await request.body.collect(upTo: 1_048_576)
        guard buffer.readableBytes > 0 else {
            throw ControlAPIError.badRequest("Request body is empty.")
        }
        let data = Data(buffer.readableBytesView)
        return try AcidScopeJSONCodec.makeDecoder().decode(T.self, from: data)
    }

    private static func decodeOptionalBody<T: Decodable>(_ type: T.Type, from request: Request) async throws -> T? {
        let buffer = try await request.body.collect(upTo: 1_048_576)
        guard buffer.readableBytes > 0 else {
            return nil
        }
        let data = Data(buffer.readableBytesView)
        return try AcidScopeJSONCodec.makeDecoder().decode(T.self, from: data)
    }

    private static func jsonResponse<T: Encodable>(_ value: T, status: HTTPResponse.Status) -> Response {
        guard let data = try? AcidScopeJSONCodec.makeEncoder().encode(value) else {
            return errorResponse(status: .internalServerError, code: "encode_error", message: "Failed to encode response.")
        }
        var headers = HTTPFields()
        headers[.contentType] = "application/json; charset=utf-8"
        headers[.cacheControl] = "no-store"
        return Response(
            status: status,
            headers: headers,
            body: .init(byteBuffer: ByteBuffer(bytes: data))
        )
    }

    private static func errorResponse(status: HTTPResponse.Status, code: String, message: String) -> Response {
        let payload = APIErrorResponse(error: message, code: code, message: message)
        guard let data = try? AcidScopeJSONCodec.makeEncoder().encode(payload) else {
            return Response(status: status)
        }
        var headers = HTTPFields()
        headers[.contentType] = "application/json; charset=utf-8"
        headers[.cacheControl] = "no-store"
        return Response(
            status: status,
            headers: headers,
            body: .init(byteBuffer: ByteBuffer(bytes: data))
        )
    }

    private static func mapAuthError(_ error: AuthError) -> Response {
        switch error {
        case .invalidClientName:
            return errorResponse(status: .badRequest, code: "invalid_client_name", message: "Client name must be 1–128 characters.")
        case .pairingInactive:
            return errorResponse(status: .unauthorized, code: "pairing_inactive", message: "No active pairing session. Start pairing in AcidScope.")
        case .pinExpired:
            return errorResponse(status: .unauthorized, code: "pin_expired", message: "Pairing PIN has expired.")
        case .invalidPin(let remaining):
            return errorResponse(status: .unauthorized, code: "invalid_pin", message: "Invalid PIN. \(remaining) attempt(s) remaining.")
        case .tooManyAttempts:
            return errorResponse(status: .tooManyRequests, code: "too_many_attempts", message: "Too many failed pairing attempts. Generate a new PIN.")
        case .unavailable(let message):
            return errorResponse(status: .notImplemented, code: "auth_unavailable", message: message)
        }
    }

    private static func mapControlError(_ error: Error) -> Response {
        if let apiError = error as? ControlAPIError {
            switch apiError {
            case .notFound(let msg):
                return errorResponse(status: .notFound, code: "not_found", message: msg)
            case .conflict(let msg):
                return errorResponse(status: .conflict, code: "conflict", message: msg)
            case .badRequest(let msg):
                return errorResponse(status: .badRequest, code: "bad_request", message: msg)
            case .serviceUnavailable(let msg):
                return errorResponse(status: .serviceUnavailable, code: "service_unavailable", message: msg)
            }
        }
        return errorResponse(status: .internalServerError, code: "internal_error", message: String(describing: error))
    }

    static func extractBearerToken(from headers: HTTPFields) -> String? {
        guard let value = headers[.authorization] else { return nil }
        let parts = value.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let token = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    static func pathOnly(from uri: String) -> String {
        guard let qIndex = uri.firstIndex(of: "?") else { return uri }
        return String(uri[..<qIndex])
    }

    static func extractTokenFromQuery(uri: String) -> String? {
        let items = parseQueryItems(from: uri)
        guard let token = items["token"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    static func parseQueryItems(from uri: String) -> [String: String] {
        guard let components = URLComponents(string: uri) ?? URLComponents(string: "http://localhost" + uri),
              let items = components.queryItems else {
            return [:]
        }
        var map: [String: String] = [:]
        for item in items {
            if let value = item.value {
                map[item.name] = value
            }
        }
        return map
    }

    static func parseBool(_ value: String?) -> Bool {
        guard let value else { return false }
        switch value.lowercased() {
        case "1", "true", "yes": return true
        default: return false
        }
    }

    static func decodePathParameter(_ value: String) -> String {
        value.removingPercentEncoding ?? value
    }
}

private final class UnauthorizedChannelRegistry: Sendable {
    private let channels = Mutex<Set<ObjectIdentifier>>(Set())

    func mark(_ id: ObjectIdentifier) {
        channels.withLock { _ = $0.insert(id) }
    }

    func consume(_ id: ObjectIdentifier) -> Bool {
        channels.withLock { $0.remove(id) != nil }
    }

    func remove(_ id: ObjectIdentifier) {
        channels.withLock { _ = $0.remove(id) }
    }
}

/// Rewrites HummingbirdWebSocket's hardcoded `400 Bad Request` declined-upgrade response
/// to `401 Unauthorized` for `/api/v1/ws` connections rejected by Bearer auth.
private final class WSUnauthorizedStatusHandler: ChannelOutboundHandler, ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias InboundIn = HTTPRequestPart
    typealias InboundOut = HTTPRequestPart
    typealias OutboundIn = HTTPResponsePart
    typealias OutboundOut = HTTPResponsePart

    private let registry: UnauthorizedChannelRegistry

    init(registry: UnauthorizedChannelRegistry) {
        self.registry = registry
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let part = unwrapOutboundIn(data)
        if case .head(var head) = part,
           head.status == .badRequest,
           registry.consume(ObjectIdentifier(context.channel)) {
            head.status = .unauthorized
            context.write(wrapOutboundOut(.head(head)), promise: promise)
            return
        }
        context.write(data, promise: promise)
    }

    func channelInactive(context: ChannelHandlerContext) {
        registry.remove(ObjectIdentifier(context.channel))
        context.fireChannelInactive()
    }
}
