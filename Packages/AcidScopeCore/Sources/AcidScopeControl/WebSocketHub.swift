import AcidScopeProtocol
import Foundation

/// Fan-out hub managing connected `/api/v1/ws` WebSocket subscribers, per-channel subscriptions,
/// rate-limited telemetry (`audio.levels` <= 15 Hz, `metrics.updated` <= 1 Hz), and instant
/// disconnect on paired client token revocation.
public actor WebSocketHub {
    public struct ConnectionHandle: Sendable {
        public let id: UUID
        public let stream: AsyncStream<String>
    }

    private struct Subscriber {
        let clientId: String?
        var channels: Set<WebSocketChannel>
        let continuation: AsyncStream<String>.Continuation
    }

    private var subscribers: [UUID: Subscriber] = [:]
    private var lastAudioLevelsSentAt: TimeInterval = 0
    private var lastMetricsSentAt: TimeInterval = 0
    private let audioLevelsMinInterval: TimeInterval = 1.0 / 15.0
    private let metricsMinInterval: TimeInterval = 1.0

    private let encoder = AcidScopeJSONCodec.makeEncoder()
    private let decoder = AcidScopeJSONCodec.makeDecoder()

    public var onConnectionCountChanged: (@Sendable (Int) -> Void)?

    public init() {}

    public func setOnConnectionCountChanged(_ callback: (@Sendable (Int) -> Void)?) {
        self.onConnectionCountChanged = callback
    }

    public var connectionCount: Int {
        subscribers.count
    }

    public func register(clientId: String?, initialSnapshot: AppStateSnapshot) -> ConnectionHandle {
        let id = UUID()
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(64))
        subscribers[id] = Subscriber(
            clientId: clientId,
            channels: [.state],
            continuation: continuation
        )
        if let text = encodeEvent(.stateSnapshot(initialSnapshot)) {
            continuation.yield(text)
        }
        onConnectionCountChanged?(subscribers.count)
        return ConnectionHandle(id: id, stream: stream)
    }

    public func unregister(connectionId: UUID) {
        guard let removed = subscribers.removeValue(forKey: connectionId) else { return }
        removed.continuation.finish()
        onConnectionCountChanged?(subscribers.count)
    }

    public func handleIncomingText(_ text: String, connectionId: UUID) {
        guard let data = text.data(using: .utf8),
              let command = try? decoder.decode(WebSocketCommand.self, from: data) else {
            return
        }

        switch command {
        case .subscribe(let channels):
            subscribers[connectionId]?.channels = Set(channels)
        case .ping(let ts):
            guard let subscriber = subscribers[connectionId],
                  let encoded = encodeEvent(.pong(ts)) else {
                return
            }
            subscriber.continuation.yield(encoded)
        }
    }

    public func broadcast(_ event: WebSocketEvent) {
        let requiredChannel = Self.channel(for: event)
        guard subscribers.values.contains(where: { $0.channels.contains(requiredChannel) }) else {
            return
        }
        guard let encoded = encodeEvent(event) else { return }
        for subscriber in subscribers.values where subscriber.channels.contains(requiredChannel) {
            subscriber.continuation.yield(encoded)
        }
    }

    public func publishAudioLevels(_ levels: AudioLevels) {
        guard subscribers.values.contains(where: { $0.channels.contains(.audioLevels) }) else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastAudioLevelsSentAt) >= audioLevelsMinInterval else {
            return
        }
        lastAudioLevelsSentAt = now
        broadcast(.audioLevels(levels))
    }

    public func publishMetrics(_ metrics: RenderMetrics) {
        guard subscribers.values.contains(where: { $0.channels.contains(.metrics) }) else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastMetricsSentAt) >= metricsMinInterval else {
            return
        }
        lastMetricsSentAt = now
        broadcast(.metricsUpdated(metrics))
    }

    public func disconnectClients(withClientId clientId: String) {
        let idsToRemove = subscribers.compactMap { id, sub in
            sub.clientId == clientId ? id : nil
        }
        guard !idsToRemove.isEmpty else { return }
        for id in idsToRemove {
            if let removed = subscribers.removeValue(forKey: id) {
                removed.continuation.finish()
            }
        }
        onConnectionCountChanged?(subscribers.count)
    }

    public func closeAll() {
        let hadSubscribers = !subscribers.isEmpty
        for subscriber in subscribers.values {
            subscriber.continuation.finish()
        }
        subscribers.removeAll()
        if hadSubscribers {
            onConnectionCountChanged?(0)
        }
    }

    private func encodeEvent(_ event: WebSocketEvent) -> String? {
        guard let data = try? encoder.encode(event) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func channel(for event: WebSocketEvent) -> WebSocketChannel {
        switch event {
        case .audioLevels:
            return .audioLevels
        case .metricsUpdated:
            return .metrics
        case .stateSnapshot, .presetChanged, .playlistsUpdated, .playbackUpdated,
             .audioUpdated, .audioSourcesChanged, .videoUpdated, .pong:
            return .state
        }
    }
}
