import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum AcidScopeClientError: Error, Equatable, Sendable {
    case unauthorized(APIErrorResponse?)
    case notFound(APIErrorResponse?)
    case rateLimited(APIErrorResponse?)
    case httpError(statusCode: Int, response: APIErrorResponse?)
    case invalidResponse
    case invalidURL(String)
    case decodingFailed(String)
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

    public func listClients() async throws -> [ClientInfo] {
        try await send(method: "GET", path: "/api/v1/auth/clients")
    }

    public func revokeClient(id: String) async throws {
        try await sendNoContent(method: "DELETE", path: "/api/v1/auth/clients/\(encodePathSegment(id))")
    }

    // MARK: - State

    public func getState() async throws -> AppStateSnapshot {
        try await send(method: "GET", path: "/api/v1/state")
    }

    // MARK: - Presets

    public func listPresets(
        query: String? = nil,
        folder: String? = nil,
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
        if let folder, !folder.isEmpty {
            items.append(URLQueryItem(name: "folder", value: folder))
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

    public func patchPreset(id: String, request: PresetPatchRequest) async throws -> PresetInfo {
        try await send(method: "PATCH", path: "/api/v1/presets/\(encodePathSegment(id))", body: request)
    }

    public func rescanPresets() async throws -> PresetRescanResponse {
        try await send(method: "POST", path: "/api/v1/presets/rescan")
    }

    // MARK: - Playlists & Tags

    public func listPlaylists() async throws -> [PresetPlaylist] {
        try await send(method: "GET", path: "/api/v1/playlists")
    }

    public func createPlaylist(_ request: PlaylistCreateRequest) async throws -> PresetPlaylist {
        try await send(method: "POST", path: "/api/v1/playlists", body: request)
    }

    public func patchPlaylist(id: String, request: PlaylistPatchRequest) async throws -> PresetPlaylist {
        try await send(method: "PATCH", path: "/api/v1/playlists/\(encodePathSegment(id))", body: request)
    }

    public func deletePlaylist(id: String) async throws {
        try await sendNoContent(method: "DELETE", path: "/api/v1/playlists/\(encodePathSegment(id))")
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

    public func listAudioSources() async throws -> AudioSourcesResponse {
        try await send(method: "GET", path: "/api/v1/audio/sources")
    }

    public func selectAudioSource(_ request: AudioSourceSelectRequest) async throws -> AudioState {
        try await send(method: "PUT", path: "/api/v1/audio/source", body: request)
    }

    public func patchAudioSettings(_ request: AudioSettingsPatchRequest) async throws -> AudioState {
        try await send(method: "PATCH", path: "/api/v1/audio/settings", body: request)
    }

    // MARK: - Video

    public func listDisplays() async throws -> [DisplayDescriptor] {
        try await send(method: "GET", path: "/api/v1/video/displays")
    }

    public func patchLocalVideo(_ request: LocalVideoPatchRequest) async throws -> LocalVideoState {
        try await send(method: "PATCH", path: "/api/v1/video/local", body: request)
    }

    public func patchNDIVideo(_ request: NDIVideoPatchRequest) async throws -> NDIVideoState {
        try await send(method: "PATCH", path: "/api/v1/video/ndi", body: request)
    }

    // MARK: - Snapshot

    public func fetchSnapshotJPEG(width: Int = 480, quality: Int = 75) async throws -> Data {
        let request = try makeRequest(
            method: "GET",
            path: "/api/v1/snapshot.jpg",
            queryItems: [
                URLQueryItem(name: "width", value: String(width)),
                URLQueryItem(name: "quality", value: String(quality))
            ],
            requiresAuth: true
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AcidScopeClientError.invalidResponse
        }
        try validate(http: http, data: data)
        return data
    }

    // MARK: - WebSocket

    #if canImport(Darwin)
    public func makeWebSocketTask() throws -> URLSessionWebSocketTask {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw AcidScopeClientError.invalidURL(baseURL.absoluteString)
        }
        components.scheme = (components.scheme?.lowercased() == "https") ? "wss" : "ws"
        let prefix = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = prefix + AcidScopeBonjourConstants.webSocketPath
        guard let wsURL = components.url else {
            throw AcidScopeClientError.invalidURL(baseURL.absoluteString)
        }
        var request = URLRequest(url: wsURL)
        if let bearerToken, !bearerToken.isEmpty {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        return session.webSocketTask(with: request)
    }
    #endif

    // MARK: - Internals

    private static let pathSegmentAllowedCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))

    private func encodePathSegment(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowedCharacters) ?? segment
    }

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
        let (data, response) = try await session.data(for: request)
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
        let (data, response) = try await session.data(for: request)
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

    private func sendNoContent(
        method: String,
        path: String,
        requiresAuth: Bool = true
    ) async throws {
        let request = try makeRequest(method: method, path: path, requiresAuth: requiresAuth)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AcidScopeClientError.invalidResponse
        }
        try validate(http: http, data: data)
    }
}
