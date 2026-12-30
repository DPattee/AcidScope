import AcidScopeProtocol
import Foundation
import Synchronization

/// Fan-out hub managing connected `/api/v1/ws` WebSocket subscribers, per-channel subscriptions,
/// O(1) lock-free subscriber-presence checks (avoiding Task allocations when nobody is subscribed),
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
        var hasDeliveredInitialSnapshot: Bool = false
        var pendingMessages: [String] = []
    }

    private var subscribers: [UUID: Subscriber] = [:]
    private var subscribersByChannel: [WebSocketChannel: Set<UUID>] = [
        .state: [],
        .audioLevels: [],
        .metrics: []
    ]

    // Lock-free atomic subscriber counters readable from any thread without actor hops.
    private nonisolated let totalSubscriberCount = Atomic<Int>(0)
    private nonisolated let audioLevelsSubscriberCount = Atomic<Int>(0)
    private nonisolated let metricsSubscriberCount = Atomic<Int>(0)

    private var lastAudioLevelsSentAt: TimeInterval = 0
    private var lastMetricsSentAt: TimeInterval = 0
    private let audioLevelsMinInterval: TimeInterval = 1.0 / 15.0
    private let metricsMinInterval: TimeInterval = 1.0

    private let encoder = AcidScopeJSONCodec.makeEncoder()
    private let decoder = AcidScopeJSONCodec.makeDecoder()

    public var onConnectionCountChanged: (@Sendable (Int) -> Void)?

    public init() {}

    /// Lock-free check returning true iff at least one WebSocket client is currently connected.
    public nonisolated var hasAnySubscribers: Bool {
        totalSubscriberCount.load(ordering: .acquiring) > 0
    }

    /// Lock-free check returning true iff at least one client subscribed to `"audio.levels"`.
    public nonisolated var hasAudioLevelsSubscribers: Bool {
        audioLevelsSubscriberCount.load(ordering: .acquiring) > 0
    }

    /// Lock-free check returning true iff at least one client subscribed to `"metrics"`.
    public nonisolated var hasMetricsSubscribers: Bool {
        metricsSubscriberCount.load(ordering: .acquiring) > 0
    }

    public func setOnConnectionCountChanged(_ callback: (@Sendable (Int) -> Void)?) {
        self.onConnectionCountChanged = callback
    }

    public var connectionCount: Int {
        subscribers.count
    }

    /// Registers a subscriber and immediately delivers `initialSnapshot`.
    public func register(clientId: String?, initialSnapshot: AppStateSnapshot) -> ConnectionHandle {
        let handle = registerPending(clientId: clientId)
        deliverInitialSnapshot(initialSnapshot, to: handle.id)
        return handle
    }

    /// Registers a subscriber on the `.state` channel before fetching the initial state snapshot,
    /// closing the window where events emitted during snapshot capture could be missed.
    public func registerPending(clientId: String?) -> ConnectionHandle {
        let id = UUID()
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(64))
        subscribers[id] = Subscriber(
            clientId: clientId,
            channels: [.state],
            continuation: continuation
        )
        subscribersByChannel[.state, default: []].insert(id)
        syncAtomicCounts()
        onConnectionCountChanged?(subscribers.count)
        return ConnectionHandle(id: id, stream: stream)
    }

    public func deliverInitialSnapshot(_ snapshot: AppStateSnapshot, to connectionId: UUID) {
        guard var subscriber = subscribers[connectionId],
              !subscriber.hasDeliveredInitialSnapshot,
              let text = encodeEvent(.stateSnapshot(snapshot)) else {
            return
        }
        subscriber.continuation.yield(text)
        subscriber.hasDeliveredInitialSnapshot = true
        if !subscriber.pendingMessages.isEmpty {
            for message in subscriber.pendingMessages {
                subscriber.continuation.yield(message)
            }
            subscriber.pendingMessages.removeAll()
        }
        subscribers[connectionId] = subscriber
    }

    public func unregister(connectionId: UUID) {
        guard let removed = subscribers.removeValue(forKey: connectionId) else { return }
        for channel in removed.channels {
            subscribersByChannel[channel]?.remove(connectionId)
        }
        removed.continuation.finish()
        syncAtomicCounts()
        onConnectionCountChanged?(subscribers.count)
    }

    public func handleIncomingText(_ text: String, connectionId: UUID) {
        guard let data = text.data(using: .utf8),
              let command = try? decoder.decode(WebSocketCommand.self, from: data) else {
            return
        }

        switch command {
        case .subscribe(let channels):
            guard var subscriber = subscribers[connectionId] else { return }
            let nextChannels = Set(channels)
            for oldChannel in subscriber.channels where !nextChannels.contains(oldChannel) {
                subscribersByChannel[oldChannel]?.remove(connectionId)
            }
            for newChannel in nextChannels where !subscriber.channels.contains(newChannel) {
                subscribersByChannel[newChannel, default: []].insert(connectionId)
            }
            subscriber.channels = nextChannels
            subscribers[connectionId] = subscriber
            syncAtomicCounts()

        case .ping(let ts):
            guard subscribers[connectionId] != nil,
                  let encoded = encodeEvent(.pong(ts)) else {
                return
            }
            yieldOrBuffer(encoded, to: connectionId)
        }
    }

    public func broadcast(_ event: WebSocketEvent) {
        let requiredChannel = Self.channel(for: event)
        guard let targetIDs = subscribersByChannel[requiredChannel], !targetIDs.isEmpty else {
            return
        }
        guard let encoded = encodeEvent(event) else { return }
        for id in targetIDs {
            yieldOrBuffer(encoded, to: id)
        }
    }

    public func publishAudioLevels(_ levels: AudioLevels) {
        guard let targetIDs = subscribersByChannel[.audioLevels], !targetIDs.isEmpty else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastAudioLevelsSentAt) >= audioLevelsMinInterval else {
            return
        }
        lastAudioLevelsSentAt = now
        guard let encoded = encodeEvent(.audioLevels(levels)) else { return }
        for id in targetIDs {
            yieldOrBuffer(encoded, to: id)
        }
    }

    public func publishMetrics(_ metrics: RenderMetrics) {
        guard let targetIDs = subscribersByChannel[.metrics], !targetIDs.isEmpty else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastMetricsSentAt) >= metricsMinInterval else {
            return
        }
        lastMetricsSentAt = now
        guard let encoded = encodeEvent(.metricsUpdated(metrics)) else { return }
        for id in targetIDs {
            yieldOrBuffer(encoded, to: id)
        }
    }

    public func disconnectClients(withClientId clientId: String) {
        let idsToRemove = subscribers.compactMap { id, sub in
            sub.clientId == clientId ? id : nil
        }
        guard !idsToRemove.isEmpty else { return }
        for id in idsToRemove {
            if let removed = subscribers.removeValue(forKey: id) {
                for channel in removed.channels {
                    subscribersByChannel[channel]?.remove(id)
                }
                removed.continuation.finish()
            }
        }
        syncAtomicCounts()
        onConnectionCountChanged?(subscribers.count)
    }

    public func closeAll() {
        let hadSubscribers = !subscribers.isEmpty
        for subscriber in subscribers.values {
            subscriber.continuation.finish()
        }
        subscribers.removeAll()
        for channel in subscribersByChannel.keys {
            subscribersByChannel[channel]?.removeAll()
        }
        syncAtomicCounts()
        if hadSubscribers {
            onConnectionCountChanged?(0)
        }
    }

    private func yieldOrBuffer(_ encoded: String, to id: UUID) {
        guard var subscriber = subscribers[id] else { return }
        if subscriber.hasDeliveredInitialSnapshot {
            subscriber.continuation.yield(encoded)
        } else {
            if subscriber.pendingMessages.count >= 64 {
                subscriber.pendingMessages.removeFirst()
            }
            subscriber.pendingMessages.append(encoded)
            subscribers[id] = subscriber
        }
    }

    private func syncAtomicCounts() {
        totalSubscriberCount.store(subscribers.count, ordering: .releasing)
        audioLevelsSubscriberCount.store(subscribersByChannel[.audioLevels]?.count ?? 0, ordering: .releasing)
        metricsSubscriberCount.store(subscribersByChannel[.metrics]?.count ?? 0, ordering: .releasing)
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
