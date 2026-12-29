import AcidScopeProtocol
import Foundation

/// Ordered FIFO event pump bridging synchronous `@MainActor` state mutations to `WebSocketHub`.
/// Eliminates per-event unstructured `Task` spawns and guarantees consecutive events
/// (e.g., `playlistsUpdated` followed by `presetChanged`) arrive at WebSocket clients in exact order.
final class WebSocketEventBroadcaster: Sendable {
    private let hub: WebSocketHub
    private let continuation: AsyncStream<WebSocketEvent>.Continuation
    private let consumerTask: Task<Void, Never>

    init(hub: WebSocketHub) {
        self.hub = hub
        let (stream, cont) = AsyncStream<WebSocketEvent>.makeStream(bufferingPolicy: .bufferingNewest(128))
        self.continuation = cont
        self.consumerTask = Task {
            for await event in stream {
                await hub.broadcast(event)
            }
        }
    }

    deinit {
        continuation.finish()
        consumerTask.cancel()
    }

    func send(_ event: WebSocketEvent) {
        guard hub.hasAnySubscribers else { return }
        continuation.yield(event)
    }

    func stop() {
        continuation.finish()
        consumerTask.cancel()
    }
}
