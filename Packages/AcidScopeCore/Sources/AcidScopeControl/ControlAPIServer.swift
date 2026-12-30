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
    public var startVisualizer: @Sendable (VisualizerLifecycleRequest) async -> AppStateSnapshot
    public var stopVisualizer: @Sendable (VisualizerLifecycleRequest) async -> AppStateSnapshot
    public var listPresets: @Sendable (
        _ query: String?,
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
    public var listPlaylists: @Sendable () async -> [PresetPlaylist]
    public var setActivePlaylist: @Sendable (ActivePlaylistSelectRequest) async throws -> AppStateSnapshot
    public var listTags: @Sendable () async -> [TagSummary]
    public var patchPlayback: @Sendable (PlaybackPatchRequest) async throws -> PlaybackState
    public var setAudioMuted: @Sendable (AudioMuteRequest) async -> AudioState
    public var fetchSnapshotJPEG: @Sendable (_ width: Int) async -> Data?

    public init(
        getHealth: @escaping @Sendable () async -> HealthResponse,
        getState: @escaping @Sendable () async -> AppStateSnapshot,
        startVisualizer: @escaping @Sendable (VisualizerLifecycleRequest) async -> AppStateSnapshot,
        stopVisualizer: @escaping @Sendable (VisualizerLifecycleRequest) async -> AppStateSnapshot,
        listPresets: @escaping @Sendable (String?, Bool, String?, String?, Int, Int) async -> PresetListResponse,
        selectPreset: @escaping @Sendable (PresetSelectRequest) async throws -> AppStateSnapshot,
        nextPreset: @escaping @Sendable (TransitionType) async -> AppStateSnapshot,
        previousPreset: @escaping @Sendable (TransitionType) async -> AppStateSnapshot,
        randomPreset: @escaping @Sendable (PresetRandomRequest) async throws -> AppStateSnapshot,
        listPlaylists: @escaping @Sendable () async -> [PresetPlaylist],
        setActivePlaylist: @escaping @Sendable (ActivePlaylistSelectRequest) async throws -> AppStateSnapshot,
        listTags: @escaping @Sendable () async -> [TagSummary],
        patchPlayback: @escaping @Sendable (PlaybackPatchRequest) async throws -> PlaybackState,
        setAudioMuted: @escaping @Sendable (AudioMuteRequest) async -> AudioState,
        fetchSnapshotJPEG: @escaping @Sendable (Int) async -> Data?
    ) {
        self.getHealth = getHealth
        self.getState = getState
        self.startVisualizer = startVisualizer
        self.stopVisualizer = stopVisualizer
        self.listPresets = listPresets
        self.selectPreset = selectPreset
        self.nextPreset = nextPreset
        self.previousPreset = previousPreset
        self.randomPreset = randomPreset
        self.listPlaylists = listPlaylists
        self.setActivePlaylist = setActivePlaylist
        self.listTags = listTags
        self.patchPlayback = patchPlayback
        self.setAudioMuted = setAudioMuted
        self.fetchSnapshotJPEG = fetchSnapshotJPEG
    }
}

/// Embedded Hummingbird 2 HTTP/1.1 + WebSocket server exposing the `/api/v1/*` contract.
/// Uses Hummingbird `RouterMiddleware` for Bearer authentication, serialized start/stop
/// transitions, cached JSON codecs, and race-free WebSocket snapshot registration.
public actor ControlAPIServer {
    public let authProvider: any ControlAuthProvider
    public let webSocketHub: WebSocketHub
    private let handlers: ControlAPIHandlers
    private let codec = ControlJSONCodec()

    private var serverTask: Task<Void, Never>?
    private var runningPort: UInt16?
    private var runningHost: String?
    private var lifecycleGeneration: UInt64 = 0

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
        lifecycleGeneration &+= 1
        let myGeneration = lifecycleGeneration

        await stopInternal()

        guard lifecycleGeneration == myGeneration else {
            throw CancellationError()
        }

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
        // Store task immediately before awaiting bind so concurrent stop()/start() cancels and joins it.
        self.serverTask = task

        do {
            let actualPort = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    gate.set(continuation)
                }
            } onCancel: {
                gate.complete(.failure(CancellationError()))
                task.cancel()
            }
            guard lifecycleGeneration == myGeneration else {
                task.cancel()
                await task.value
                throw CancellationError()
            }
            self.runningPort = actualPort
            self.runningHost = host
            return actualPort
        } catch {
            if lifecycleGeneration == myGeneration {
                self.serverTask = nil
                self.runningPort = nil
                self.runningHost = nil
            }
            task.cancel()
            await task.value
            throw error
        }
    }

    public func stop() async {
        lifecycleGeneration &+= 1
        await stopInternal()
    }

    private func stopInternal() async {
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
                let isLoopback = Self.isLoopbackAddress(channel.remoteAddress)
                guard let token,
                      let client = await authProvider.authenticate(bearerToken: token, isLoopback: isLoopback) else {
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
                // Register subscriber BEFORE capturing initial snapshot so no intermediate events are missed.
                let handle = await webSocketHub.registerPending(clientId: authenticatedClientId)
                let snapshot = await handlers.getState()
                await webSocketHub.deliverInitialSnapshot(snapshot, to: handle.id)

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

    private func buildRouter() -> Router<ControlRequestContext> {
        let router = Router(context: ControlRequestContext.self)
        let handlers = self.handlers
        let authProvider = self.authProvider
        let codec = self.codec

        // Unauthenticated routes: only /api/v1/health and /api/v1/auth/pair
        router.get("/api/v1/health") { _, _ in
            let payload = await handlers.getHealth()
            return codec.jsonResponse(payload, status: .ok)
        }

        router.post("/api/v1/auth/pair") { request, _ in
            let body: PairingRequest
            do {
                body = try await codec.decodeRequiredBody(PairingRequest.self, from: request)
            } catch {
                return codec.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid pairing request body.")
            }

            do {
                let response = try await authProvider.pair(request: body)
                return codec.jsonResponse(response, status: .created)
            } catch let authError as AuthError {
                return Self.mapAuthError(authError, codec: codec)
            } catch {
                return codec.errorResponse(status: .internalServerError, code: "internal_error", message: String(describing: error))
            }
        }

        // Bearer-authenticated route group
        let authed = router.group("/api/v1")
        authed.add(middleware: BearerAuthMiddleware(authProvider: authProvider, codec: codec))

        // State
        authed.get("/state") { _, _ in
            let state = await handlers.getState()
            return codec.jsonResponse(state, status: .ok)
        }

        // Visualizer Lifecycle
        authed.post("/visualizer/start") { request, _ in
            let body: VisualizerLifecycleRequest?
            do {
                body = try await codec.decodeOptionalBody(VisualizerLifecycleRequest.self, from: request)
            } catch {
                return codec.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid visualizer start payload.")
            }
            let state = await handlers.startVisualizer(body ?? VisualizerLifecycleRequest())
            return codec.jsonResponse(state, status: .ok)
        }

        authed.post("/visualizer/stop") { request, _ in
            let body: VisualizerLifecycleRequest?
            do {
                body = try await codec.decodeOptionalBody(VisualizerLifecycleRequest.self, from: request)
            } catch {
                return codec.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid visualizer stop payload.")
            }
            let state = await handlers.stopVisualizer(body ?? VisualizerLifecycleRequest())
            return codec.jsonResponse(state, status: .ok)
        }

        // Presets
        authed.get("/presets") { request, _ in
            let params = request.uri.queryParameters
            let q = params.get("q")
            let favoritesOnly = Self.parseBool(params.get("favoritesOnly"))
            let tag = params.get("tag")
            let playlistId = params.get("playlistId")
            let limit = max(1, min(Int(params.get("limit") ?? "") ?? 50, 500))
            let offset = max(0, Int(params.get("offset") ?? "") ?? 0)
            let result = await handlers.listPresets(q, favoritesOnly, tag, playlistId, limit, offset)
            return codec.jsonResponse(result, status: .ok)
        }

        authed.post("/presets/select") { request, _ in
            let body: PresetSelectRequest
            do {
                body = try await codec.decodeRequiredBody(PresetSelectRequest.self, from: request)
            } catch {
                return codec.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid preset select payload.")
            }
            do {
                let state = try await handlers.selectPreset(body)
                return codec.jsonResponse(state, status: .ok)
            } catch {
                return Self.mapControlError(error, codec: codec)
            }
        }

        authed.post("/presets/next") { request, _ in
            let body: PresetStepRequest?
            do {
                body = try await codec.decodeOptionalBody(PresetStepRequest.self, from: request)
            } catch {
                return codec.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid preset step payload.")
            }
            let state = await handlers.nextPreset(body?.transition ?? .soft)
            return codec.jsonResponse(state, status: .ok)
        }

        authed.post("/presets/previous") { request, _ in
            let body: PresetStepRequest?
            do {
                body = try await codec.decodeOptionalBody(PresetStepRequest.self, from: request)
            } catch {
                return codec.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid preset step payload.")
            }
            let state = await handlers.previousPreset(body?.transition ?? .soft)
            return codec.jsonResponse(state, status: .ok)
        }

        authed.post("/presets/random") { request, _ in
            let body: PresetRandomRequest?
            do {
                body = try await codec.decodeOptionalBody(PresetRandomRequest.self, from: request)
            } catch {
                return codec.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid random preset payload.")
            }
            do {
                let state = try await handlers.randomPreset(body ?? PresetRandomRequest())
                return codec.jsonResponse(state, status: .ok)
            } catch {
                return Self.mapControlError(error, codec: codec)
            }
        }

        // Playlists & Tags
        authed.get("/playlists") { _, _ in
            let playlists = await handlers.listPlaylists()
            return codec.jsonResponse(playlists, status: .ok)
        }

        authed.put("/playlists/active") { request, _ in
            let body: ActivePlaylistSelectRequest
            do {
                body = try await codec.decodeRequiredBody(ActivePlaylistSelectRequest.self, from: request)
            } catch {
                return codec.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid active playlist payload.")
            }
            do {
                let state = try await handlers.setActivePlaylist(body)
                return codec.jsonResponse(state, status: .ok)
            } catch {
                return Self.mapControlError(error, codec: codec)
            }
        }

        authed.get("/tags") { _, _ in
            let tags = await handlers.listTags()
            return codec.jsonResponse(tags, status: .ok)
        }

        // Playback
        authed.patch("/playback") { request, _ in
            let body: PlaybackPatchRequest
            do {
                body = try await codec.decodeRequiredBody(PlaybackPatchRequest.self, from: request)
            } catch {
                return codec.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid playback patch payload.")
            }
            do {
                let updated = try await handlers.patchPlayback(body)
                return codec.jsonResponse(updated, status: .ok)
            } catch {
                return Self.mapControlError(error, codec: codec)
            }
        }

        // Audio
        authed.put("/audio/mute") { request, _ in
            let body: AudioMuteRequest
            do {
                body = try await codec.decodeRequiredBody(AudioMuteRequest.self, from: request)
            } catch {
                return codec.errorResponse(status: .badRequest, code: "bad_request", message: "Invalid audio mute payload.")
            }
            let state = await handlers.setAudioMuted(body)
            return codec.jsonResponse(state, status: .ok)
        }

        // Snapshot JPEG
        authed.get("/snapshot.jpg") { request, _ in
            let width = max(64, min(Int(request.uri.queryParameters.get("width") ?? "") ?? 480, 1920))

            guard let jpeg = await handlers.fetchSnapshotJPEG(width) else {
                return codec.errorResponse(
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

        // WebSocket fallback when upgrade was declined (auth middleware returns 401 when unauthorized)
        authed.get("/ws") { _, _ in
            codec.errorResponse(
                status: .upgradeRequired,
                code: "upgrade_required",
                message: "WebSocket upgrade required."
            )
        }

        return router
    }

    // MARK: - Auth & Error Helpers

    static func isLoopbackAddress(_ address: SocketAddress?) -> Bool {
        guard let address else { return false }
        return isLoopbackIP(address.ipAddress)
    }

    static func isLoopbackIP(_ ip: String?) -> Bool {
        guard let raw = ip?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return false
        }
        if raw == "::1" || raw == "0:0:0:0:0:0:0:1" {
            return true
        }
        if raw.hasPrefix("127.") {
            return true
        }
        if raw.hasPrefix("::ffff:127.") {
            return true
        }
        return false
    }

    private static func mapAuthError(_ error: AuthError, codec: ControlJSONCodec) -> Response {
        switch error {
        case .invalidClientName:
            return codec.errorResponse(status: .badRequest, code: "invalid_client_name", message: "Client name must be 1–128 characters.")
        case .pairingInactive:
            return codec.errorResponse(status: .unauthorized, code: "pairing_inactive", message: "No active pairing session. Start pairing in AcidScope.")
        case .pinExpired:
            return codec.errorResponse(status: .unauthorized, code: "pin_expired", message: "Pairing PIN has expired.")
        case .invalidPin(let remaining):
            return codec.errorResponse(status: .unauthorized, code: "invalid_pin", message: "Invalid PIN. \(remaining) attempt(s) remaining.")
        case .tooManyAttempts:
            return codec.errorResponse(status: .tooManyRequests, code: "too_many_attempts", message: "Too many failed pairing attempts. Generate a new PIN.")
        case .unavailable(let message):
            return codec.errorResponse(status: .notImplemented, code: "auth_unavailable", message: message)
        }
    }

    private static func mapControlError(_ error: Error, codec: ControlJSONCodec) -> Response {
        if let apiError = error as? ControlAPIError {
            switch apiError {
            case .notFound(let msg):
                return codec.errorResponse(status: .notFound, code: "not_found", message: msg)
            case .conflict(let msg):
                return codec.errorResponse(status: .conflict, code: "conflict", message: msg)
            case .badRequest(let msg):
                return codec.errorResponse(status: .badRequest, code: "bad_request", message: msg)
            case .serviceUnavailable(let msg):
                return codec.errorResponse(status: .serviceUnavailable, code: "service_unavailable", message: msg)
            }
        }
        return codec.errorResponse(status: .internalServerError, code: "internal_error", message: String(describing: error))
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

    static func parseBool(_ value: String?) -> Bool {
        guard let value else { return false }
        switch value.lowercased() {
        case "1", "true", "yes": return true
        default: return false
        }
    }
}

private final class ControlJSONCodec: @unchecked Sendable {
    private let encoderBox = Mutex<JSONEncoder>(AcidScopeJSONCodec.makeEncoder())
    private let decoderBox = Mutex<JSONDecoder>(AcidScopeJSONCodec.makeDecoder())

    func decodeRequiredBody<T: Decodable & Sendable>(_ type: T.Type, from request: Request) async throws -> T {
        let buffer = try await request.body.collect(upTo: 1_048_576)
        guard buffer.readableBytes > 0 else {
            throw ControlAPIError.badRequest("Request body is empty.")
        }
        let data = Data(buffer.readableBytesView)
        return try decoderBox.withLock { try $0.decode(T.self, from: data) }
    }

    func decodeOptionalBody<T: Decodable & Sendable>(_ type: T.Type, from request: Request) async throws -> T? {
        let buffer = try await request.body.collect(upTo: 1_048_576)
        guard buffer.readableBytes > 0 else {
            return nil
        }
        let data = Data(buffer.readableBytesView)
        return try decoderBox.withLock { try $0.decode(T.self, from: data) }
    }

    func jsonResponse<T: Encodable>(_ value: T, status: HTTPResponse.Status) -> Response {
        guard let data = encoderBox.withLock({ try? $0.encode(value) }) else {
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

    func errorResponse(status: HTTPResponse.Status, code: String, message: String) -> Response {
        let payload = APIErrorResponse(error: message, code: code, message: message)
        guard let data = encoderBox.withLock({ try? $0.encode(payload) }) else {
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
}

private struct BearerAuthMiddleware: RouterMiddleware {
    let authProvider: any ControlAuthProvider
    let codec: ControlJSONCodec

    func handle(
        _ request: Request,
        context: ControlRequestContext,
        next: (Request, ControlRequestContext) async throws -> Response
    ) async throws -> Response {
        if authProvider.authRequired {
            let token = ControlAPIServer.extractBearerToken(from: request.headers)
            let isLoopback = ControlAPIServer.isLoopbackAddress(context.remoteAddress)
            guard let token,
                  await authProvider.authenticate(bearerToken: token, isLoopback: isLoopback) != nil else {
                return codec.errorResponse(
                    status: .unauthorized,
                    code: "unauthorized",
                    message: "Missing or invalid Bearer token."
                )
            }
        }
        return try await next(request, context)
    }
}

private struct ControlRequestContext: RequestContext {
    var coreContext: CoreRequestContextStorage
    let remoteAddress: SocketAddress?

    init(source: ApplicationRequestContextSource) {
        self.coreContext = .init(source: source)
        self.remoteAddress = source.channel.remoteAddress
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
