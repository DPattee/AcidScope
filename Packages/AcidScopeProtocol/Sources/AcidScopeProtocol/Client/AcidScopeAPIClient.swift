import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum AcidScopeClientError: Error, Equatable, LocalizedError, Sendable {
    case unauthorized(APIErrorResponse?)
    case notFound(APIErrorResponse?)
    case rateLimited(APIErrorResponse?)
    case httpError(statusCode: Int, response: APIErrorResponse?)
    case invalidResponse
    case invalidURL(String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized(let response):
            return response?.message ?? response?.error ?? "Unauthorized: missing or invalid Bearer token."
        case .notFound(let response):
            return response?.message ?? response?.error ?? "Requested resource was not found."
        case .rateLimited(let response):
            return response?.message ?? response?.error ?? "Too many requests. Please try again."
        case .httpError(let statusCode, let response):
            if let message = response?.message ?? response?.error, !message.isEmpty {
                return "HTTP \(statusCode): \(message)"
            }
            return "Request failed with HTTP status \(statusCode)."
        case .invalidResponse:
            return "Received an invalid non-HTTP response from server."
        case .invalidURL(let raw):
            return "Invalid URL: \(raw)"
        case .decodingFailed(let detail):
            return "Failed to decode server response: \(detail)"
        }
    }
}

/// Type-safe REST & WebSocket client covering the complete `/api/v1` contract.
public struct AcidScopeAPIClient: Sendable {
    public let baseURL: URL
    public let bearerToken: String?
    public let session: URLSession

    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        baseURL: URL,
        bearerToken: String? = nil,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.bearerToken = bearerToken
        self.session = session
        self.encoder = AcidScopeJSONCodec.makeEncoder()
        self.decoder = AcidScopeJSONCodec.makeDecoder()
    }

    // MARK: - Health & Auth

    public func health() async throws -> HealthResponse {
        try await send(method: "GET", path: "/api/v1/health", requiresAuth: false)
    }

    public func pair(_ request: PairingRequest) async throws -> PairingResponse {
        try await send(method: "POST", path: "/api/v1/auth/pair", body: request, requiresAuth: false)
    }

    // MARK: - State

    public func getState() async throws -> AppStateSnapshot {
        try await send(method: "GET", path: "/api/v1/state")
    }

    // MARK: - Visualizer Lifecycle

    public func startVisualizer(_ request: VisualizerLifecycleRequest = VisualizerLifecycleRequest()) async throws -> AppStateSnapshot {
        try await send(method: "POST", path: "/api/v1/visualizer/start", body: request)
    }

    public func stopVisualizer(_ request: VisualizerLifecycleRequest = VisualizerLifecycleRequest()) async throws -> AppStateSnapshot {
        try await send(method: "POST", path: "/api/v1/visualizer/stop", body: request)
    }

    // MARK: - Presets

    public func listPresets(
        query: String? = nil,
        favoritesOnly: Bool? = nil,
        tag: String? = nil,
        playlistId: String? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) async throws -> PresetListResponse {
        var items: [URLQueryItem] = []
        if let query, !query.isEmpty {
            items.append(URLQueryItem(name: "q", value: query))
        }
        if let favoritesOnly {
            items.append(URLQueryItem(name: "favoritesOnly", value: favoritesOnly ? "true" : "false"))
        }
        if let tag, !tag.isEmpty {
            items.append(URLQueryItem(name: "tag", value: tag))
        }
        if let playlistId, !playlistId.isEmpty {
            items.append(URLQueryItem(name: "playlistId", value: playlistId))
        }
        if let limit {
            items.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        if let offset {
            items.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        return try await send(method: "GET", path: "/api/v1/presets", queryItems: items)
    }

    public func selectPreset(_ request: PresetSelectRequest) async throws -> AppStateSnapshot {
        try await send(method: "POST", path: "/api/v1/presets/select", body: request)
    }

    public func nextPreset(_ request: PresetStepRequest = PresetStepRequest()) async throws -> AppStateSnapshot {
        try await send(method: "POST", path: "/api/v1/presets/next", body: request)
    }

    public func previousPreset(_ request: PresetStepRequest = PresetStepRequest()) async throws -> AppStateSnapshot {
        try await send(method: "POST", path: "/api/v1/presets/previous", body: request)
    }

    public func randomPreset(_ request: PresetRandomRequest = PresetRandomRequest()) async throws -> AppStateSnapshot {
        try await send(method: "POST", path: "/api/v1/presets/random", body: request)
    }

    // MARK: - Playlists & Tags

    public func listPlaylists() async throws -> [PresetPlaylist] {
        try await send(method: "GET", path: "/api/v1/playlists")
    }

    public func setActivePlaylist(_ request: ActivePlaylistSelectRequest) async throws -> AppStateSnapshot {
        try await send(method: "PUT", path: "/api/v1/playlists/active", body: request)
    }

    public func listTags() async throws -> [TagSummary] {
        try await send(method: "GET", path: "/api/v1/tags")
    }

    // MARK: - Playback

    public func patchPlayback(_ request: PlaybackPatchRequest) async throws -> PlaybackState {
        try await send(method: "PATCH", path: "/api/v1/playback", body: request)
    }

    // MARK: - Audio

    public func setAudioMuted(_ request: AudioMuteRequest) async throws -> AudioState {
        try await send(method: "PUT", path: "/api/v1/audio/mute", body: request)
    }

    // MARK: - Snapshot

    public func fetchSnapshotJPEG(width: Int = 480) async throws -> Data {
        let request = try makeRequest(
            method: "GET",
            path: "/api/v1/snapshot.jpg",
            queryItems: [
                URLQueryItem(name: "width", value: String(width))
            ],
            requiresAuth: true
        )
        let (data, response) = try await performDataRequest(request)
        guard let http = response as? HTTPURLResponse else {
            throw AcidScopeClientError.invalidResponse
        }
        try validate(http: http, data: data)
        return data
    }

    // MARK: - WebSocket

    public func webSocketURL() throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw AcidScopeClientError.invalidURL(baseURL.absoluteString)
        }
        components.scheme = (components.scheme?.lowercased() == "https") ? "wss" : "ws"
        let prefix = components.percentEncodedPath.hasSuffix("/")
            ? String(components.percentEncodedPath.dropLast())
            : components.percentEncodedPath
        components.percentEncodedPath = prefix + AcidScopeBonjourConstants.webSocketPath
        guard let wsURL = components.url else {
            throw AcidScopeClientError.invalidURL(baseURL.absoluteString)
        }
        return wsURL
    }

    #if canImport(Darwin)
    public func makeWebSocketTask() throws -> URLSessionWebSocketTask {
        let wsURL = try webSocketURL()
        var request = URLRequest(url: wsURL)
        if let bearerToken, !bearerToken.isEmpty {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        return session.webSocketTask(with: request)
    }
    #endif

    // MARK: - Internals

    private func makeRequest(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        bodyData: Data? = nil,
        requiresAuth: Bool
    ) throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw AcidScopeClientError.invalidURL(baseURL.absoluteString)
        }
        let existingPath = components.percentEncodedPath
        let prefix = existingPath.hasSuffix("/") ? String(existingPath.dropLast()) : existingPath
        components.percentEncodedPath = prefix + path
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw AcidScopeClientError.invalidURL(path)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bodyData {
            request.httpBody = bodyData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if requiresAuth, let bearerToken, !bearerToken.isEmpty {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func validate(http: HTTPURLResponse, data: Data) throws {
        switch http.statusCode {
        case 200...299:
            return
        case 401:
            throw AcidScopeClientError.unauthorized(try? decoder.decode(APIErrorResponse.self, from: data))
        case 404:
            throw AcidScopeClientError.notFound(try? decoder.decode(APIErrorResponse.self, from: data))
        case 429:
            throw AcidScopeClientError.rateLimited(try? decoder.decode(APIErrorResponse.self, from: data))
        default:
            throw AcidScopeClientError.httpError(
                statusCode: http.statusCode,
                response: try? decoder.decode(APIErrorResponse.self, from: data)
            )
        }
    }

    private func send<Response: Decodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        requiresAuth: Bool = true
    ) async throws -> Response {
        let request = try makeRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            requiresAuth: requiresAuth
        )
        let (data, response) = try await performDataRequest(request)
        guard let http = response as? HTTPURLResponse else {
            throw AcidScopeClientError.invalidResponse
        }
        try validate(http: http, data: data)
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw AcidScopeClientError.decodingFailed(String(describing: error))
        }
    }

    private func send<Body: Encodable, Response: Decodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Body,
        requiresAuth: Bool = true
    ) async throws -> Response {
        let bodyData = try encoder.encode(body)
        let request = try makeRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            bodyData: bodyData,
            requiresAuth: requiresAuth
        )
        let (data, response) = try await performDataRequest(request)
        guard let http = response as? HTTPURLResponse else {
            throw AcidScopeClientError.invalidResponse
        }
        try validate(http: http, data: data)
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw AcidScopeClientError.decodingFailed(String(describing: error))
        }
    }

    private func performDataRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        #if canImport(Darwin)
        return try await session.data(for: request)
        #else
        let taskBox = DataTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let response else {
                        continuation.resume(throwing: AcidScopeClientError.invalidResponse)
                        return
                    }
                    continuation.resume(returning: (data ?? Data(), response))
                }
                taskBox.set(task)
                task.resume()
            }
        } onCancel: {
            taskBox.cancel()
        }
        #endif
    }
}

#if !canImport(Darwin)
private final class DataTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false

    func set(_ newTask: URLSessionDataTask) {
        lock.lock()
        task = newTask
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel {
            newTask.cancel()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let current = task
        lock.unlock()
        current?.cancel()
    }
}
#endif
