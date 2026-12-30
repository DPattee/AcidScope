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
            #expect(map["folder"] == nil)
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

        let list = try await client.listPresets(query: "tunnel", favoritesOnly: true, tag: "retro", playlistId: "pl-1", limit: 20, offset: 5)
        #expect(list.limit == 20)
        #expect(list.offset == 5)
    }

    @Test func mutationsUseBearerAuthAndExpectedPaths() async throws {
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
            case ("POST", "/api/v1/visualizer/start"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(state))
            case ("POST", "/api/v1/visualizer/stop"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(state))
            case ("POST", "/api/v1/presets/select"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(state))
            case ("POST", "/api/v1/presets/next"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(state))
            case ("POST", "/api/v1/presets/previous"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(state))
            case ("POST", "/api/v1/presets/random"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(state))
            case ("PATCH", "/api/v1/playback"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(PlaybackState(isPresetLocked: true)))
            case ("PUT", "/api/v1/audio/mute"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode(state.audio))
            case ("GET", "/api/v1/snapshot.jpg"):
                let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let map = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
                #expect(map["width"] == "480")
                #expect(map["quality"] == nil)
                return (self.response(url: req.url!, status: 200), Data([0xFF, 0xD8, 0xFF, 0xD9]))
            default:
                return (self.response(url: req.url!, status: 404), Data())
            }
        }

        let client = makeClient()
        _ = try await client.startVisualizer(VisualizerLifecycleRequest(local: true))
        _ = try await client.stopVisualizer()
        _ = try await client.selectPreset(PresetSelectRequest(presetId: "abc", transition: .hard))
        _ = try await client.nextPreset()
        _ = try await client.previousPreset(PresetStepRequest(transition: .hard))
        _ = try await client.randomPreset(PresetRandomRequest(favoritesOnly: true, transition: .soft))
        let pb = try await client.patchPlayback(PlaybackPatchRequest(isPresetLocked: true))
        #expect(pb.isPresetLocked == true)
        _ = try await client.setAudioMuted(AudioMuteRequest(isMuted: true))
        let jpeg = try await client.fetchSnapshotJPEG(width: 480)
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

    @Test func webSocketURLConvertsSchemesAndPreservesBasePath() throws {
        let httpClient = AcidScopeAPIClient(baseURL: URL(string: "http://127.0.0.1:8765")!, bearerToken: "tok")
        #expect(try httpClient.webSocketURL().absoluteString == "ws://127.0.0.1:8765/api/v1/ws")

        let httpsClient = AcidScopeAPIClient(baseURL: URL(string: "https://acid.example.com/proxy/")!, bearerToken: "tok")
        #expect(try httpsClient.webSocketURL().absoluteString == "wss://acid.example.com/proxy/api/v1/ws")
    }

    @Test func discoveredHostCodableAndBaseURL() throws {
        let host = DiscoveredAcidScopeHost(
            name: "Studio Mac",
            host: "192.168.1.42",
            port: 8765,
            serverId: "srv-1",
            apiVersion: 1,
            webSocketPath: "/api/v1/ws",
            authScheme: "bearer",
            addresses: ["192.168.1.42"]
        )
        let data = try encoder.encode(host)
        let decoded = try AcidScopeJSONCodec.makeDecoder().decode(DiscoveredAcidScopeHost.self, from: data)
        #expect(decoded == host)
        #expect(decoded.baseURL?.absoluteString == "http://192.168.1.42:8765")

        let ipv6Host = DiscoveredAcidScopeHost(name: "IPv6 Mac", host: "::1", port: 9000)
        #expect(ipv6Host.baseURL?.absoluteString == "http://[::1]:9000")
    }

    @Test func pairingURLBaseURLSupportsIPv6() throws {
        let ipv6Pairing = AcidScopePairingURL(serverId: "srv-v6", host: "::1", port: 8765, pin: "123456")
        #expect(ipv6Pairing.baseURL?.absoluteString == "http://[::1]:8765")

        let bracketed = AcidScopePairingURL(serverId: "srv-v6", host: "[fe80::1]", port: 9000, pin: "123456")
        #expect(bracketed.baseURL?.absoluteString == "http://[fe80::1]:9000")

        let ipv4 = AcidScopePairingURL(serverId: "srv-v4", host: "192.168.1.10", port: 8765, pin: "123456")
        #expect(ipv4.baseURL?.absoluteString == "http://192.168.1.10:8765")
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

    @Test func webSocketTerminationMappingHandlesCloseCodesAnd401() {
        let dummyError = URLError(.networkConnectionLost)

        let normal = URLSessionAcidScopeWebSocketConnection.mapTermination(
            closeCode: .normalClosure,
            closeReason: nil,
            response: nil,
            error: dummyError
        )
        #expect(normal == nil)

        let goingAway = URLSessionAcidScopeWebSocketConnection.mapTermination(
            closeCode: .goingAway,
            closeReason: Data("bye".utf8),
            response: nil,
            error: dummyError
        ) as? AcidScopeWebSocketError
        #expect(goingAway == .connectionClosed(code: 1001, reason: "bye"))

        let unauthResponse = HTTPURLResponse(
            url: URL(string: "ws://127.0.0.1:8765/api/v1/ws")!,
            statusCode: 401,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )
        let unauth = URLSessionAcidScopeWebSocketConnection.mapTermination(
            closeCode: .invalid,
            closeReason: nil,
            response: unauthResponse,
            error: dummyError
        ) as? AcidScopeWebSocketError
        #expect(unauth == .unauthorized)

        let failed = URLSessionAcidScopeWebSocketConnection.mapTermination(
            closeCode: .invalid,
            closeReason: nil,
            response: nil,
            error: dummyError
        ) as? AcidScopeWebSocketError
        if case .connectionFailed = failed {
            // expected
        } else {
            Issue.record("Expected .connectionFailed, got \(String(describing: failed))")
        }
    }
    #endif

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
            let encodedPath = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
            switch (req.httpMethod, encodedPath) {
            case ("GET", "/api/v1/playlists"):
                return (self.response(url: req.url!, status: 200), try self.encoder.encode([playlist]))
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
        let updatedState = try await client.setActivePlaylist(ActivePlaylistSelectRequest(playlistId: "pl/1"))
        #expect(updatedState.activePlaylistId == "pl/1")
        let tags = try await client.listTags()
        #expect(tags == [TagSummary(tag: "retro", count: 3)])
    }
}
