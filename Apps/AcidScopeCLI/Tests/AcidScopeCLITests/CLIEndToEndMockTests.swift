import AcidScopeProtocol
import ArgumentParser
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AcidScopeCLICore

private final class CLIMockURLProtocol: URLProtocol, @unchecked Sendable {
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
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class OutputCapture: @unchecked Sendable {
    private let lock = NSLock()
    var stdout = ""
    var stderr = ""

    var writer: CLIOutputWriter {
        CLIOutputWriter(
            stdout: { [weak self] text in
                guard let self else { return }
                self.lock.lock()
                self.stdout += text
                self.lock.unlock()
            },
            stderr: { [weak self] text in
                guard let self else { return }
                self.lock.lock()
                self.stderr += text
                self.lock.unlock()
            }
        )
    }
}

private struct MockDiscoverer: AcidScopeDiscovering {
    let hosts: [DiscoveredAcidScopeHost]
    func discover(timeout: TimeInterval) async throws -> [DiscoveredAcidScopeHost] { hosts }
}

private final class MockWebSocketConnection: AcidScopeWebSocketConnection, @unchecked Sendable {
    let events: AsyncThrowingStream<WebSocketEvent, Error>
    private let sendError: Error?
    private let lock = NSLock()
    private(set) var sentCommands: [WebSocketCommand] = []
    private(set) var closed = false

    init(events: [WebSocketEvent], sendError: Error? = nil) {
        self.sendError = sendError
        self.events = AsyncThrowingStream { continuation in
            for event in events {
                continuation.yield(event)
            }
            continuation.finish()
        }
    }

    func send(_ command: WebSocketCommand) async throws {
        if let sendError {
            throw sendError
        }
        lock.withLock {
            sentCommands.append(command)
        }
    }

    func close() async {
        lock.withLock {
            closed = true
        }
    }
}

private final class MockWebSocketTransport: AcidScopeWebSocketTransport, @unchecked Sendable {
    let connection: MockWebSocketConnection
    private let lock = NSLock()
    private(set) var lastURL: URL?
    private(set) var lastToken: String?

    init(connection: MockWebSocketConnection) {
        self.connection = connection
    }

    func connect(to url: URL, bearerToken: String?) async throws -> any AcidScopeWebSocketConnection {
        lock.withLock {
            lastURL = url
            lastToken = bearerToken
        }
        return connection
    }
}

@Suite(.serialized)
struct CLIEndToEndMockTests {
    private let encoder = AcidScopeJSONCodec.makeEncoder()

    private func makeSnapshot() -> AppStateSnapshot {
        AppStateSnapshot(
            serverId: "srv-mock",
            serverName: "Mock Mac",
            updatedAt: Date(timeIntervalSince1970: 1_734_738_000),
            playback: PlaybackState(isPaused: false, isPresetLocked: false, isShuffled: true, presetDurationSec: 30, softCutDurationSec: 3, beatSensitivity: 1.2),
            currentPreset: PresetInfo(id: "p1", slug: "alpha-wave", title: "Alpha Wave", author: "Neon", folder: "Starter", fileName: "Neon - Alpha Wave.milk"),
            historyIndex: 0,
            presetCount: 1,
            audio: AudioState(activeSource: ActiveAudioSource(type: .systemTap, displayName: "System Audio")),
            video: VideoState(local: LocalVideoState(enabled: true), ndi: NDIVideoState(enabled: false))
        )
    }

    private func withMockEnvironment(
        wsEvents: [WebSocketEvent] = [],
        wsSendError: Error? = nil,
        processEnvironment: [String: String] = [:],
        discoveredHosts: [DiscoveredAcidScopeHost] = [
            DiscoveredAcidScopeHost(name: "Mock Mac", host: "192.168.1.99", port: 8765, serverId: "srv-mock")
        ],
        inputReader: @escaping @Sendable (String) -> String? = { _ in nil },
        _ body: (OutputCapture, CLIConfigStore, MockWebSocketTransport) async throws -> Void
    ) async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-cli-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = CLIConfigPaths(
            configDirectory: tempDir,
            configFile: tempDir.appendingPathComponent("config.json"),
            localTokenFile: tempDir.appendingPathComponent("local.token")
        )
        try Data("mock-local-token\n".utf8).write(to: paths.localTokenFile)
        let store = CLIConfigStore(paths: paths)
        let capture = OutputCapture()
        let wsConn = MockWebSocketConnection(events: wsEvents, sendError: wsSendError)
        let wsTransport = MockWebSocketTransport(connection: wsConn)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CLIMockURLProtocol.self]
        let session = URLSession(configuration: config)

        let previous = CLIRuntime.current
        defer { CLIRuntime.current = previous }

        CLIRuntime.current = CLIEnvironment(
            configStore: store,
            processEnvironment: processEnvironment,
            apiClientFactory: { url, token in
                AcidScopeAPIClient(baseURL: url, bearerToken: token, session: session)
            },
            webSocketTransport: wsTransport,
            discoverer: MockDiscoverer(hosts: discoveredHosts),
            output: capture.writer,
            inputReader: inputReader,
            defaultClientName: { "Test CLI" }
        )

        try await body(capture, store, wsTransport)
    }

    @Test func executesFullCommandFlowAgainstMockServer() async throws {
        let snapshot = makeSnapshot()
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xD9])

        try await withMockEnvironment(wsEvents: [
            .stateSnapshot(snapshot),
            .audioLevels(AudioLevels(rmsL: 0.4, rmsR: 0.35, peakL: 0.8, peakR: 0.7, bass: 0.9, mid: 0.5, treble: 0.2, isSilent: false))
        ]) { capture, store, wsTransport in
            CLIMockURLProtocol.handler = { req in
                let path = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                switch (req.httpMethod, path) {
                case ("POST", "/api/v1/auth/pair"):
                    let body = PairingResponse(clientId: "c1", token: "paired-tok", serverId: "srv-mock", serverName: "Mock Mac")
                    return (resp, try self.encoder.encode(body))
                case ("GET", "/api/v1/state"):
                    #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer mock-local-token")
                    return (resp, try self.encoder.encode(snapshot))
                case ("POST", "/api/v1/presets/next"):
                    return (resp, try self.encoder.encode(snapshot))
                case ("PUT", "/api/v1/audio/mute"):
                    return (resp, try self.encoder.encode(AudioState(activeSource: snapshot.audio.activeSource, settings: AudioSettings(isMuted: true))))
                case ("GET", "/api/v1/snapshot.jpg"):
                    return (resp, jpegBytes)
                default:
                    return (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
                }
            }

            // 1. status --json
            var statusCmd = try AcidScopeCommand.parseAsRoot(["status", "--json"]) as! any AsyncParsableCommand
            try await statusCmd.run()
            let decodedStatus = try AcidScopeJSONCodec.makeDecoder().decode(AppStateSnapshot.self, from: Data(capture.stdout.utf8))
            #expect(decodedStatus.serverId == "srv-mock")

            // 2. pair saves profile cleanly
            capture.stdout = ""
            var pairCmd = try AcidScopeCommand.parseAsRoot(["pair", "--host", "192.168.1.99:8765", "--pin", "123456", "--profile", "mock", "--json"]) as! any AsyncParsableCommand
            try await pairCmd.run()
            let saved = try store.loadConfig()
            #expect(saved.profiles["mock"]?.token == "paired-tok")

            // 3. watch --levels --json --count 2
            capture.stdout = ""
            var watchCmd = try AcidScopeCommand.parseAsRoot(["watch", "--host", "127.0.0.1:8765", "--levels", "--json", "--count", "2"]) as! any AsyncParsableCommand
            try await watchCmd.run()
            let lines = capture.stdout.split(separator: "\n")
            #expect(lines.count == 2)
            #expect(wsTransport.lastToken == "mock-local-token")
            #expect(wsTransport.connection.sentCommands == [.subscribe(channels: [.state, .audioLevels])])

            // 4. snapshot saves JPEG
            let snapURL = store.paths.configDirectory.appendingPathComponent("out.jpg")
            capture.stdout = ""
            var snapCmd = try AcidScopeCommand.parseAsRoot(["snapshot", "--host", "127.0.0.1:8765", "--width", "240", "-o", snapURL.path, "--json"]) as! any AsyncParsableCommand
            try await snapCmd.run()
            #expect(try Data(contentsOf: snapURL) == jpegBytes)

            // 5. profile list/use/remove --json never leak plaintext tokens
            for args in [
                ["profile", "list", "--json"],
                ["profile", "use", "mock", "--json"],
                ["profile", "remove", "mock", "--json"]
            ] {
                capture.stdout = ""
                var cmd = try AcidScopeCommand.parseAsRoot(args) as! any AsyncParsableCommand
                try await cmd.run()
                #expect(!capture.stdout.contains("paired-tok"), "\(args) leaked bearer token")
            }
        }
    }

    @Test func watchClosesConnectionWhenSubscribeSendFails() async throws {
        try await withMockEnvironment(wsSendError: AcidScopeWebSocketError.unauthorized) { _, _, wsTransport in
            var watchCmd = try AcidScopeCommand.parseAsRoot(["watch", "--host", "127.0.0.1:8765"]) as! any AsyncParsableCommand
            do {
                try await watchCmd.run()
                Issue.record("Expected unauthorized error from send")
            } catch let error as AcidScopeWebSocketError {
                #expect(error == .unauthorized)
            }
            #expect(wsTransport.connection.closed == true)
        }
    }

    @Test func pairHandlesIPv6URIServerMismatchEnvURLAndSingleMultiHostPrompt() async throws {
        final class PromptCounter: @unchecked Sendable {
            private let lock = NSLock()
            var prompts: [String] = []
            func record(_ p: String) {
                lock.withLock { prompts.append(p) }
            }
        }

        // 1. Mismatched serverId in pairing URI throws without saving profile
        try await withMockEnvironment { _, store, _ in
            CLIMockURLProtocol.handler = { req in
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                let body = PairingResponse(clientId: "c1", token: "tok", serverId: "srv-other", serverName: "Other Mac")
                return (resp, try self.encoder.encode(body))
            }
            var pairCmd = try AcidScopeCommand.parseAsRoot([
                "pair", "--uri", "acidscope://pair?id=srv-expected&host=::1&port=8765&pin=123456", "--profile", "bad-id"
            ]) as! any AsyncParsableCommand
            do {
                try await pairCmd.run()
                Issue.record("Expected server ID mismatch error")
            } catch {
                #expect(error.localizedDescription.contains("Server ID mismatch"))
            }
            let saved = try store.loadConfig()
            #expect(saved.profiles["bad-id"] == nil)
        }

        // 2. IPv6 pairing URI with matching serverId succeeds and targets [::1]:8765
        try await withMockEnvironment { _, store, _ in
            CLIMockURLProtocol.handler = { req in
                #expect(req.url?.host == "::1" || req.url?.host == "[::1]")
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                let body = PairingResponse(clientId: "c1", token: "tok-v6", serverId: "srv-v6", serverName: "IPv6 Mac")
                return (resp, try self.encoder.encode(body))
            }
            var pairCmd = try AcidScopeCommand.parseAsRoot([
                "pair", "--uri", "acidscope://pair?id=srv-v6&host=::1&port=8765&pin=123456", "--profile", "v6", "--json"
            ]) as! any AsyncParsableCommand
            try await pairCmd.run()
            #expect(try store.loadConfig().profiles["v6"]?.baseURL == "http://[::1]:8765")
        }

        // 3. ACIDSCOPE_URL is honored by pair when --host and --uri are omitted
        try await withMockEnvironment(processEnvironment: ["ACIDSCOPE_URL": "http://10.0.0.42:9000"]) { _, store, _ in
            CLIMockURLProtocol.handler = { req in
                #expect(req.url?.host == "10.0.0.42")
                #expect(req.url?.port == 9000)
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                let body = PairingResponse(clientId: "c1", token: "tok-env", serverId: "srv-env", serverName: "Env Mac")
                return (resp, try self.encoder.encode(body))
            }
            var pairCmd = try AcidScopeCommand.parseAsRoot(["pair", "--pin", "654321", "--profile", "env-mac"]) as! any AsyncParsableCommand
            try await pairCmd.run()
            #expect(try store.loadConfig().profiles["env-mac"]?.baseURL == "http://10.0.0.42:9000")
        }

        // 4. Multi-host discovery prints hosts to stderr and empty Enter only prompts once (defaults to discovered[0])
        let counter = PromptCounter()
        try await withMockEnvironment(
            discoveredHosts: [
                DiscoveredAcidScopeHost(name: "Studio A", host: "192.168.1.10", port: 8765, serverId: "srv-a"),
                DiscoveredAcidScopeHost(name: "Studio B", host: "192.168.1.11", port: 8765, serverId: "srv-b")
            ],
            inputReader: { prompt in
                counter.record(prompt)
                return ""
            }
        ) { capture, store, _ in
            CLIMockURLProtocol.handler = { req in
                #expect(req.url?.host == "192.168.1.10")
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                let body = PairingResponse(clientId: "c1", token: "tok-multi", serverId: "srv-a", serverName: "Studio A")
                return (resp, try self.encoder.encode(body))
            }
            var pairCmd = try AcidScopeCommand.parseAsRoot(["pair", "--pin", "112233", "--profile", "multi"]) as! any AsyncParsableCommand
            try await pairCmd.run()
            #expect(counter.prompts.count == 1)
            #expect(capture.stderr.contains("Studio A"))
            #expect(capture.stderr.contains("Studio B"))
            #expect(try store.loadConfig().profiles["multi"]?.baseURL == "http://192.168.1.10:8765")
        }
    }

    @Test func rejectsInfiniteAndNaNNumericArguments() async throws {
        try await withMockEnvironment { _, _, _ in
            let cases: [[String]] = [
                ["discover", "--timeout", "inf"],
                ["discover", "--timeout", "nan"],
                ["playback", "duration", "inf"],
                ["playback", "duration", "nan"],
                ["playback", "soft-cut", "inf"],
                ["playback", "soft-cut", "nan"],
                ["playback", "beat", "inf"],
                ["playback", "beat", "nan"]
            ]
            for args in cases {
                var cmd = try AcidScopeCommand.parseAsRoot(args) as! any AsyncParsableCommand
                do {
                    try await cmd.run()
                    Issue.record("Expected ValidationError for \(args)")
                } catch is ValidationError {
                    // expected
                }
            }
        }
    }
}

#if !canImport(Darwin)
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket

struct NIOWebSocketTransportTests {
    @Test func nioTransportConnectsSendsSubscribesReceivesAndRejectsUnauthorized() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

        let encoder = AcidScopeJSONCodec.makeEncoder()
        let sampleEventData = try encoder.encode(WebSocketEvent.pong(9876))
        let sampleEventText = String(decoding: sampleEventData, as: UTF8.self)

        final class ServerHandler: ChannelInboundHandler, @unchecked Sendable {
            typealias InboundIn = WebSocketFrame
            typealias OutboundOut = WebSocketFrame

            let initialText: String
            var sawSubscribe = false

            init(initialText: String) {
                self.initialText = initialText
            }

            func handlerAdded(context: ChannelHandlerContext) {
                var buf = context.channel.allocator.buffer(capacity: initialText.utf8.count)
                buf.writeString(initialText)
                context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .text, data: buf)), promise: nil)
            }

            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                let frame = unwrapInboundIn(data)
                switch frame.opcode {
                case .text:
                    var payload = frame.unmaskedData
                    let text = payload.readString(length: payload.readableBytes) ?? ""
                    if text.contains("subscribe") {
                        sawSubscribe = true
                        var buf = context.channel.allocator.buffer(capacity: 32)
                        buf.writeString(#"{"type":"pong","ts":1234}"#)
                        context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .text, data: buf)), promise: nil)
                    }
                case .connectionClose:
                    context.close(promise: nil)
                default:
                    break
                }
            }
        }

        final class HTTPUnauthorizedFallbackHandler: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
            typealias InboundIn = HTTPServerRequestPart
            typealias OutboundOut = HTTPServerResponsePart

            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                let part = unwrapInboundIn(data)
                if case .end = part {
                    var headers = HTTPHeaders()
                    headers.add(name: "Content-Length", value: "0")
                    headers.add(name: "Connection", value: "close")
                    let respHead = HTTPResponseHead(version: .http1_1, status: .unauthorized, headers: headers)
                    context.write(wrapOutboundOut(.head(respHead)), promise: nil)
                    context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
                    context.close(promise: nil)
                }
            }
        }

        let upgrader = NIOWebSocketServerUpgrader(
            shouldUpgrade: { channel, head in
                guard head.headers.first(name: "Authorization") == "Bearer valid-token" else {
                    return channel.eventLoop.makeSucceededFuture(nil)
                }
                return channel.eventLoop.makeSucceededFuture(HTTPHeaders())
            },
            upgradePipelineHandler: { channel, _ in
                channel.pipeline.addHandler(ServerHandler(initialText: sampleEventText))
            }
        )

        let serverChannel = try await ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                let config: NIOHTTPServerUpgradeSendableConfiguration = (
                    upgraders: [upgrader],
                    completionHandler: { context in
                        _ = context.pipeline.removeHandler(name: "http-unauth-fallback")
                    }
                )
                return channel.pipeline.configureHTTPServerPipeline(withServerUpgrade: config).flatMap {
                    channel.pipeline.addHandler(HTTPUnauthorizedFallbackHandler(), name: "http-unauth-fallback")
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()

        do {
            let port = try #require(serverChannel.localAddress?.port)
            let wsURL = URL(string: "ws://127.0.0.1:\(port)/api/v1/ws")!
            let transport = NIOWebSocketTransport()

            // 1. Authorized connection receives initial event and replies to subscribe
            let conn = try await transport.connect(to: wsURL, bearerToken: "valid-token")
            var iterator = conn.events.makeAsyncIterator()
            let first = try await iterator.next()
            #expect(first == .pong(9876))
            try await conn.send(.subscribe(channels: [.state]))
            let second = try await iterator.next()
            #expect(second == .pong(1234))
            await conn.close()

            // 2. Unauthorized connection fails cleanly with .unauthorized
            do {
                _ = try await transport.connect(to: wsURL, bearerToken: "bad-token")
                Issue.record("Expected unauthorized error")
            } catch let error as AcidScopeWebSocketError {
                #expect(error == .unauthorized)
            }

            // 3. IPv6 Host header bracketing
            #expect(NIOWebSocketTransport.makeHostHeader(host: "::1", port: 8765) == "[::1]:8765")
            #expect(NIOWebSocketTransport.makeHostHeader(host: "[::1]", port: 8765) == "[::1]:8765")
            #expect(NIOWebSocketTransport.makeHostHeader(host: "127.0.0.1", port: 8765) == "127.0.0.1:8765")
            #expect(NIOWebSocketTransport.makeHostHeader(host: "::1", port: nil) == "[::1]")

            try? await serverChannel.close().get()
            try? await group.shutdownGracefully()
        } catch {
            try? await serverChannel.close().get()
            try? await group.shutdownGracefully()
            throw error
        }
    }

    @Test func nioTransportConnectFailureDoesNotLeakPromise() async throws {
        // Bind and immediately close to get an unused loopback port.
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let server = try await ServerBootstrap(group: group).bind(host: "127.0.0.1", port: 0).get()
        let closedPort = try #require(server.localAddress?.port)
        try await server.close().get()
        try await group.shutdownGracefully()

        let transport = NIOWebSocketTransport()
        let wsURL = URL(string: "ws://127.0.0.1:\(closedPort)/api/v1/ws")!
        do {
            _ = try await transport.connect(to: wsURL, bearerToken: "tok")
            Issue.record("Expected connection failure")
        } catch let error as AcidScopeWebSocketError {
            if case .connectionFailed = error {
                // expected
            } else {
                Issue.record("Expected .connectionFailed, got \(error)")
            }
        }
    }
}
#endif
