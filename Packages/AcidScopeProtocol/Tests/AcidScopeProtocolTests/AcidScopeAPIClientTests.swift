import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AcidScopeProtocol

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    nonisolated(unsafe) static var handler: Handler?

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

@Suite(.serialized)
struct AcidScopeAPIClientTests {
    private let baseURL = URL(string: "http://127.0.0.1:8765")!
    private let encoder = AcidScopeJSONCodec.makeEncoder()

    private func makeClient(token: String? = "test-token") -> AcidScopeAPIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        return AcidScopeAPIClient(baseURL: baseURL, bearerToken: token, session: session)
    }

    private func response(url: URL, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
    }

    @Test func healthDoesNotRequireAuth() async throws {
        MockURLProtocol.handler = { req in
            #expect(req.httpMethod == "GET")
            #expect(req.url?.path == "/api/v1/health")
            #expect(req.value(forHTTPHeaderField: "Authorization") == nil)
            let body = try self.encoder.encode(HealthResponse(serverId: "s1", serverName: "Mac", version: "0.1.0"))
            return (self.response(url: req.url!, status: 200), body)
        }
        let client = makeClient(token: "should-not-send")
        let health = try await client.health()
        #expect(health.serverId == "s1")
        #expect(health.apiVersion == 1)
    }

    @Test func pairSendsPayloadWithoutAuth() async throws {
        MockURLProtocol.handler = { req in
            #expect(req.httpMethod == "POST")
            #expect(req.url?.path == "/api/v1/auth/pair")
            #expect(req.value(forHTTPHeaderField: "Authorization") == nil)
            let body = try self.encoder.encode(PairingResponse(clientId: "c1", token: "tok123", serverId: "s1", serverName: "Mac"))
            return (self.response(url: req.url!, status: 200), body)
        }
        let client = makeClient(token: nil)
        let paired = try await client.pair(PairingRequest(pin: "482910", clientName: "CLI", clientType: .cli))
        #expect(paired.token == "tok123")
    }

    @Test func getStateAndListPresetsWithQueryParamsAndBearerAuth() async throws {
        let now = Date(timeIntervalSince1970: 1_734_738_000)
        let state = AppStateSnapshot(
            serverId: "s1",
            serverName: "Mac",
            updatedAt: now,
            audio: AudioState(activeSource: ActiveAudioSource(type: .systemTap, displayName: "System"))
        )

        MockURLProtocol.handler = { req in
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
            if req.url?.path == "/api/v1/state" {
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(state))
            }
            #expect(req.url?.path == "/api/v1/presets")
            let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let map = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            #expect(map["q"] == "tunnel")
            #expect(map["folder"] == "Starter")
            #expect(map["favoritesOnly"] == "true")
            #expect(map["tag"] == "retro")
            #expect(map["playlistId"] == "pl-1")
            #expect(map["limit"] == "20")
            #expect(map["offset"] == "5")
            let list = PresetListResponse(items: [], totalCount: 0, limit: 20, offset: 5)
            return (self.response(url: req.url!, status: 200), try self.encoder.encode(list))
        }

        let client = makeClient()
        let gotState = try await client.getState()
        #expect(gotState == state)

        let list = try await client.listPresets(query: "tunnel", folder: "Starter", favoritesOnly: true, tag: "retro", playlistId: "pl-1", limit: 20, offset: 5)
        #expect(list.limit == 20)
        #expect(list.offset == 5)
    }

    @Test func mutationsAndSnapshotJPEG() async throws {
        let now = Date(timeIntervalSince1970: 1_734_738_000)
        let state = AppStateSnapshot(
            serverId: "s1",
            serverName: "Mac",
            updatedAt: now,
            audio: AudioState(activeSource: ActiveAudioSource(type: .systemTap, displayName: "System"))
        )

        MockURLProtocol.handler = { req in
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
            switch (req.httpMethod, req.url?.path) {
            case ("POST", "/api/v1/presets/select"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(state))
            case ("PATCH", "/api/v1/playback"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(PlaybackState(isPresetLocked: true)))
            case ("PUT", "/api/v1/audio/source"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(state.audio))
            case ("PATCH", "/api/v1/video/ndi"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(NDIVideoState(enabled: true)))
            case ("GET", "/api/v1/snapshot.jpg"):
                return (self.response(url: req.url!, status: 200), Data([0xFF, 0xD8, 0xFF, 0xD9]))
            default:
                return (self.response(url: req.url!, status: 404), Data())
            }
        }

        let client = makeClient()
        _ = try await client.selectPreset(PresetSelectRequest(presetId: "abc", transition: .hard))
        let pb = try await client.patchPlayback(PlaybackPatchRequest(isPresetLocked: true))
        #expect(pb.isPresetLocked == true)
        _ = try await client.selectAudioSource(AudioSourceSelectRequest(type: .systemTap))
        let ndi = try await client.patchNDIVideo(NDIVideoPatchRequest(enabled: true))
        #expect(ndi.enabled == true)
        let jpeg = try await client.fetchSnapshotJPEG(width: 480, quality: 75)
        #expect(jpeg.starts(with: [0xFF, 0xD8]))
    }

    @Test func unauthorizedThrowsStructuredError() async {
        MockURLProtocol.handler = { req in
            let err = APIErrorResponse(error: "Invalid token", code: "UNAUTHORIZED")
            return (self.response(url: req.url!, status: 401), try self.encoder.encode(err))
        }
        let client = makeClient(token: "bad-token")
        do {
            _ = try await client.getState()
            Issue.record("Expected unauthorized error")
        } catch let error as AcidScopeClientError {
            #expect(error == .unauthorized(APIErrorResponse(error: "Invalid token", code: "UNAUTHORIZED")))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    #if canImport(Darwin)
    @Test func webSocketTaskUsesWSAndBearerHeader() throws {
        let client = makeClient(token: "ws-token")
        let task = try client.makeWebSocketTask()
        defer { task.cancel() }
        #expect(task.originalRequest?.url?.scheme == "ws")
        #expect(task.originalRequest?.url?.path == "/api/v1/ws")
        #expect(task.originalRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer ws-token")
    }
    #endif

    @Test func pathSegmentEncodingEscapesSlashesWithoutDoubleEncoding() async throws {
        MockURLProtocol.handler = { req in
            let encoded = req.url?.path(percentEncoded: true) ?? ""
            if req.httpMethod == "PATCH" {
                #expect(encoded == "/api/v1/presets/folder%2Fpreset%201")
                let preset = PresetInfo(id: "folder/preset 1", title: "Test", folder: "Starter", fileName: "Test.milk", isFavorite: true)
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(preset))
            }
            #expect(encoded == "/api/v1/auth/clients/client%2F1")
            return (self.response(url: req.url!, status: 204), Data())
        }

        let client = makeClient()
        _ = try await client.patchPreset(id: "folder/preset 1", request: PresetPatchRequest(isFavorite: true))
        try await client.revokeClient(id: "client/1")
    }

    @Test func playlistsAndTagsEndpoints() async throws {
        let now = Date(timeIntervalSince1970: 1_734_738_000)
        let playlist = PresetPlaylist(id: "pl/1", name: "Club Set", presetIds: ["p1", "p2"], createdAt: now, updatedAt: now)
        let state = AppStateSnapshot(
            serverId: "s1",
            serverName: "Mac",
            updatedAt: now,
            activePlaylistId: "pl/1",
            activePlaylistName: "Club Set",
            audio: AudioState(activeSource: ActiveAudioSource(type: .systemTap, displayName: "System"))
        )

        MockURLProtocol.handler = { req in
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
            let encodedPath = req.url?.path(percentEncoded: true) ?? ""
            switch (req.httpMethod, encodedPath) {
            case ("GET", "/api/v1/playlists"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode([playlist]))
            case ("POST", "/api/v1/playlists"):
                return (self.response(url: req.url!, status: 201), try self.encoder.encode(playlist))
            case ("PATCH", "/api/v1/playlists/pl%2F1"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(playlist))
            case ("DELETE", "/api/v1/playlists/pl%2F1"):
                return (self.response(url: req.url!, status: 204), Data())
            case ("PUT", "/api/v1/playlists/active"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(state))
            case ("GET", "/api/v1/tags"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode([TagSummary(tag: "retro", count: 3)]))
            default:
                Issue.record("Unexpected request: \(req.httpMethod ?? "?") \(encodedPath)")
                return (self.response(url: req.url!, status: 404), Data())
            }
        }

        let client = makeClient()
        let listed = try await client.listPlaylists()
        #expect(listed == [playlist])
        let created = try await client.createPlaylist(PlaylistCreateRequest(name: "Club Set", presetIds: ["p1", "p2"]))
        #expect(created == playlist)
        let patched = try await client.patchPlaylist(id: "pl/1", request: PlaylistPatchRequest(name: "Club Set"))
        #expect(patched == playlist)
        try await client.deletePlaylist(id: "pl/1")
        let updatedState = try await client.setActivePlaylist(ActivePlaylistSelectRequest(playlistId: "pl/1"))
        #expect(updatedState.activePlaylistId == "pl/1")
        let tags = try await client.listTags()
        #expect(tags == [TagSummary(tag: "retro", count: 3)])
    }
}
