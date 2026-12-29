#if !canImport(Darwin)
import AcidScopeProtocol
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket

/// SwiftNIO WebSocket transport for Linux and Windows `acidscope watch`.
public struct NIOWebSocketTransport: AcidScopeWebSocketTransport {
    public init() {}

    public func connect(to url: URL, bearerToken: String?) async throws -> any AcidScopeWebSocketConnection {
        guard let scheme = url.scheme?.lowercased(), scheme == "ws" || scheme == "wss" else {
            throw AcidScopeWebSocketError.invalidURL(url.absoluteString)
        }
        if scheme == "wss" {
            throw AcidScopeWebSocketError.connectionFailed("TLS (wss://) is not yet supported on this platform transport.")
        }
        guard let host = url.host, !host.isEmpty else {
            throw AcidScopeWebSocketError.invalidURL(url.absoluteString)
        }
        let port = url.port ?? 80
        let requestURI: String = {
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let path = (comps?.percentEncodedPath.isEmpty == false) ? comps!.percentEncodedPath : "/"
            if let query = comps?.percentEncodedQuery, !query.isEmpty {
                return "\(path)?\(query)"
            }
            return path
        }()

        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        var capturedContinuation: AsyncThrowingStream<WebSocketEvent, Error>.Continuation!
        let stream = AsyncThrowingStream<WebSocketEvent, Error> { continuation in
            capturedContinuation = continuation
        }
        let upgradePromise = group.next().makePromise(of: Void.self)
        let wsHandler = NIOWebSocketEventHandler(
            streamContinuation: capturedContinuation,
            upgradePromise: upgradePromise
        )

        let key = Self.makeWebSocketKey()
        let upgrader = NIOWebSocketClientUpgrader(
            requestKey: key,
            maxFrameSize: 1 * 1024 * 1024,
            upgradePipelineHandler: { channel, _ in
                channel.pipeline.addHandler(wsHandler)
            }
        )

        let bootstrap = ClientBootstrap(group: group)
            .connectTimeout(.seconds(5))
            .channelInitializer { channel in
                let config: NIOHTTPClientUpgradeSendableConfiguration = (
                    upgraders: [upgrader],
                    completionHandler: { context in
                        _ = context.pipeline.removeHandler(name: "acidscope-ws-upgrade-status")
                    }
                )
                return channel.pipeline.addHTTPClientHandlers(
                    leftOverBytesStrategy: .forwardBytes,
                    withClientUpgrade: config
                ).flatMap {
                    channel.pipeline.addHandler(
                        NIOUpgradeStatusHandler(upgradePromise: upgradePromise),
                        name: "acidscope-ws-upgrade-status"
                    )
                }
            }

        let channel: Channel
        do {
            channel = try await bootstrap.connect(host: host, port: port).get()
        } catch {
            let wsError = AcidScopeWebSocketError.connectionFailed(String(describing: error))
            upgradePromise.fail(wsError)
            capturedContinuation.finish()
            try? await group.shutdownGracefully()
            throw wsError
        }

        do {
            var headers = HTTPHeaders()
            headers.add(name: "Host", value: Self.makeHostHeader(host: host, port: url.port))
            if let bearerToken, !bearerToken.isEmpty {
                headers.add(name: "Authorization", value: "Bearer \(bearerToken)")
            }
            let httpHead = HTTPRequestHead(
                version: .http1_1,
                method: .GET,
                uri: requestURI,
                headers: headers
            )
            channel.write(HTTPClientRequestPart.head(httpHead), promise: nil)
            try await channel.writeAndFlush(HTTPClientRequestPart.end(nil)).get()

            let timeoutTask = channel.eventLoop.scheduleTask(in: .seconds(5)) {
                upgradePromise.fail(AcidScopeWebSocketError.connectionFailed("WebSocket upgrade handshake timed out."))
            }
            defer { timeoutTask.cancel() }
            try await upgradePromise.futureResult.get()
        } catch {
            upgradePromise.fail(error)
            try? await channel.close().get()
            capturedContinuation.finish()
            try? await group.shutdownGracefully()
            if let wsError = error as? AcidScopeWebSocketError {
                throw wsError
            }
            throw AcidScopeWebSocketError.connectionFailed(String(describing: error))
        }

        let closeState = NIOCloseState(
            channel: channel,
            group: group,
            continuation: capturedContinuation
        )
        capturedContinuation.onTermination = { _ in
            Task {
                await closeState.close()
            }
        }

        return NIOWebSocketConnection(
            events: stream,
            channel: channel,
            closeState: closeState
        )
    }

    static func makeHostHeader(host: String, port: Int?) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedHost: String
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
            normalizedHost = trimmed
        } else if trimmed.contains(":") {
            normalizedHost = "[\(trimmed)]"
        } else {
            normalizedHost = trimmed
        }
        return port.map { "\(normalizedHost):\($0)" } ?? normalizedHost
    }

    private static func makeWebSocketKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0...255)
        }
        return Data(bytes).base64EncodedString()
    }
}

private final class NIOCloseState: @unchecked Sendable {
    private let channel: Channel
    private let group: MultiThreadedEventLoopGroup
    private let continuation: AsyncThrowingStream<WebSocketEvent, Error>.Continuation
    private let lock = NSLock()
    private var isClosed = false

    init(
        channel: Channel,
        group: MultiThreadedEventLoopGroup,
        continuation: AsyncThrowingStream<WebSocketEvent, Error>.Continuation
    ) {
        self.channel = channel
        self.group = group
        self.continuation = continuation
    }

    func close() async {
        let shouldClose = lock.withLock { () -> Bool in
            if isClosed { return false }
            isClosed = true
            return true
        }
        guard shouldClose else { return }

        if channel.isActive {
            var closeData = channel.allocator.buffer(capacity: 2)
            closeData.writeInteger(UInt16(1000))
            let frame = WebSocketFrame(
                fin: true,
                opcode: .connectionClose,
                maskKey: WebSocketMaskingKey.random(),
                data: closeData
            )
            try? await channel.writeAndFlush(frame).get()
            try? await channel.close().get()
        }
        continuation.finish()
        try? await group.shutdownGracefully()
    }
}

private final class NIOWebSocketConnection: AcidScopeWebSocketConnection, @unchecked Sendable {
    let events: AsyncThrowingStream<WebSocketEvent, Error>

    private let channel: Channel
    private let closeState: NIOCloseState
    private let encoder = AcidScopeJSONCodec.makeEncoder()

    init(
        events: AsyncThrowingStream<WebSocketEvent, Error>,
        channel: Channel,
        closeState: NIOCloseState
    ) {
        self.events = events
        self.channel = channel
        self.closeState = closeState
    }

    func send(_ command: WebSocketCommand) async throws {
        let data: Data
        do {
            data = try encoder.encode(command)
        } catch {
            throw AcidScopeWebSocketError.encodingFailed(String(describing: error))
        }
        var buffer = channel.allocator.buffer(capacity: data.count)
        buffer.writeBytes(data)
        let maskKey = WebSocketMaskingKey.random()
        let frame = WebSocketFrame(fin: true, opcode: .text, maskKey: maskKey, data: buffer)
        try await channel.writeAndFlush(frame).get()
    }

    func close() async {
        await closeState.close()
    }
}

private final class NIOUpgradeStatusHandler: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias InboundIn = HTTPClientResponsePart
    typealias InboundOut = HTTPClientResponsePart

    private let upgradePromise: EventLoopPromise<Void>

    init(upgradePromise: EventLoopPromise<Void>) {
        self.upgradePromise = upgradePromise
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)
        if case .head(let head) = part, head.status != .switchingProtocols {
            if head.status == .unauthorized {
                upgradePromise.fail(AcidScopeWebSocketError.unauthorized)
            } else {
                upgradePromise.fail(AcidScopeWebSocketError.connectionFailed("Unexpected HTTP status \(head.status.code)"))
            }
            return
        }
        context.fireChannelRead(data)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        upgradePromise.fail(error)
        context.fireErrorCaught(error)
    }

    func channelInactive(context: ChannelHandlerContext) {
        upgradePromise.fail(AcidScopeWebSocketError.connectionClosed(code: nil, reason: "Connection closed before upgrade completed."))
        context.fireChannelInactive()
    }
}

private final class NIOWebSocketEventHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    private let streamContinuation: AsyncThrowingStream<WebSocketEvent, Error>.Continuation
    private let upgradePromise: EventLoopPromise<Void>
    private let decoder = AcidScopeJSONCodec.makeDecoder()
    private var accumulatedBytes: [UInt8] = []
    private var accumulatingText = false

    init(
        streamContinuation: AsyncThrowingStream<WebSocketEvent, Error>.Continuation,
        upgradePromise: EventLoopPromise<Void>
    ) {
        self.streamContinuation = streamContinuation
        self.upgradePromise = upgradePromise
    }

    func handlerAdded(context: ChannelHandlerContext) {
        upgradePromise.succeed(())
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        switch frame.opcode {
        case .text:
            var payload = frame.unmaskedData
            let bytes = payload.readBytes(length: payload.readableBytes) ?? []
            if frame.fin {
                accumulatingText = false
                accumulatedBytes.removeAll(keepingCapacity: true)
                emitTextPayload(Data(bytes))
            } else {
                accumulatingText = true
                accumulatedBytes = bytes
            }

        case .continuation:
            guard accumulatingText else { return }
            var payload = frame.unmaskedData
            let bytes = payload.readBytes(length: payload.readableBytes) ?? []
            accumulatedBytes.append(contentsOf: bytes)
            if frame.fin {
                let complete = Data(accumulatedBytes)
                accumulatingText = false
                accumulatedBytes.removeAll(keepingCapacity: true)
                emitTextPayload(complete)
            }

        case .ping:
            let pong = WebSocketFrame(
                fin: true,
                opcode: .pong,
                maskKey: WebSocketMaskingKey.random(),
                data: frame.unmaskedData
            )
            context.writeAndFlush(wrapOutboundOut(pong), promise: nil)

        case .connectionClose:
            var payload = frame.unmaskedData
            let code: Int? = payload.readInteger(as: UInt16.self).map(Int.init)
            let reason = payload.readString(length: payload.readableBytes)
            streamContinuation.finish(throwing: (code == 1000 || code == nil) ? nil : AcidScopeWebSocketError.connectionClosed(code: code, reason: reason))
            context.close(promise: nil)

        default:
            break
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        streamContinuation.finish(throwing: AcidScopeWebSocketError.connectionFailed(String(describing: error)))
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        streamContinuation.finish()
        context.fireChannelInactive()
    }

    private func emitTextPayload(_ data: Data) {
        do {
            let event = try decoder.decode(WebSocketEvent.self, from: data)
            streamContinuation.yield(event)
        } catch {
            streamContinuation.finish(throwing: AcidScopeWebSocketError.decodingFailed(String(describing: error)))
        }
    }
}
#endif
