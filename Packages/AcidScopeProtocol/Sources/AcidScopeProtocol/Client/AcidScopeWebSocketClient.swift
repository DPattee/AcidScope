import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum AcidScopeWebSocketError: Error, Equatable, LocalizedError, Sendable {
    case invalidURL(String)
    case unauthorized
    case connectionFailed(String)
    case connectionClosed(code: Int?, reason: String?)
    case encodingFailed(String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "Invalid WebSocket URL: \(raw)"
        case .unauthorized:
            return "WebSocket authentication failed (HTTP 401): missing or invalid Bearer token."
        case .connectionFailed(let message):
            return "WebSocket connection failed: \(message)"
        case .connectionClosed(let code, let reason):
            switch (code, reason) {
            case let (c?, r?) where !r.isEmpty:
                return "WebSocket closed (\(c)): \(r)"
            case let (c?, _):
                return "WebSocket closed (\(c))."
            case let (_, r?) where !r.isEmpty:
                return "WebSocket closed: \(r)"
            default:
                return "WebSocket connection closed."
            }
        case .encodingFailed(let message):
            return "Failed to encode WebSocket command: \(message)"
        case .decodingFailed(let message):
            return "Failed to decode WebSocket event: \(message)"
        }
    }
}

/// Platform-neutral active WebSocket connection to AcidScope's `/api/v1/ws` endpoint.
public protocol AcidScopeWebSocketConnection: Sendable {
    var events: AsyncThrowingStream<WebSocketEvent, Error> { get }
    func send(_ command: WebSocketCommand) async throws
    func close() async
}

/// Platform-neutral factory for establishing authenticated WebSocket connections.
public protocol AcidScopeWebSocketTransport: Sendable {
    func connect(to url: URL, bearerToken: String?) async throws -> any AcidScopeWebSocketConnection
}

#if canImport(Darwin)
public struct URLSessionAcidScopeWebSocketTransport: AcidScopeWebSocketTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func connect(to url: URL, bearerToken: String?) async throws -> any AcidScopeWebSocketConnection {
        guard let scheme = url.scheme?.lowercased(), scheme == "ws" || scheme == "wss" else {
            throw AcidScopeWebSocketError.invalidURL(url.absoluteString)
        }
        var request = URLRequest(url: url)
        if let bearerToken, !bearerToken.isEmpty {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        let task = session.webSocketTask(with: request)
        let connection = URLSessionAcidScopeWebSocketConnection(task: task)
        connection.start()
        return connection
    }
}

final class URLSessionAcidScopeWebSocketConnection: AcidScopeWebSocketConnection, @unchecked Sendable {
    let events: AsyncThrowingStream<WebSocketEvent, Error>

    private let task: URLSessionWebSocketTask
    private let continuation: AsyncThrowingStream<WebSocketEvent, Error>.Continuation
    private let encoder = AcidScopeJSONCodec.makeEncoder()
    private let decoder = AcidScopeJSONCodec.makeDecoder()
    private let stateLock = NSLock()
    private var readTask: Task<Void, Never>?
    private var isClosed = false

    init(task: URLSessionWebSocketTask) {
        self.task = task
        var capturedContinuation: AsyncThrowingStream<WebSocketEvent, Error>.Continuation!
        self.events = AsyncThrowingStream { continuation in
            capturedContinuation = continuation
        }
        self.continuation = capturedContinuation
        self.continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.cancelInternal()
        }
    }

    func start() {
        task.resume()
        let reader = Task { [weak self] in
            guard let self else { return }
            await self.receiveLoop()
        }
        stateLock.lock()
        let alreadyClosed = isClosed
        if !alreadyClosed {
            readTask = reader
        }
        stateLock.unlock()
        if alreadyClosed {
            reader.cancel()
        }
    }

    func send(_ command: WebSocketCommand) async throws {
        let data: Data
        do {
            data = try encoder.encode(command)
        } catch {
            throw AcidScopeWebSocketError.encodingFailed(String(describing: error))
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw AcidScopeWebSocketError.encodingFailed("UTF-8 encoding failed")
        }
        do {
            try await task.send(.string(text))
        } catch {
            throw mapError(error)
        }
    }

    func close() async {
        cancelInternal()
    }

    private func cancelInternal() {
        stateLock.lock()
        if isClosed {
            stateLock.unlock()
            return
        }
        isClosed = true
        let reader = readTask
        readTask = nil
        stateLock.unlock()

        reader?.cancel()
        task.cancel(with: .goingAway, reason: nil)
        continuation.finish()
    }

    private func receiveLoop() async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                let data: Data
                switch message {
                case .string(let text):
                    data = Data(text.utf8)
                case .data(let payload):
                    data = payload
                @unknown default:
                    continue
                }
                let event: WebSocketEvent
                do {
                    event = try decoder.decode(WebSocketEvent.self, from: data)
                } catch {
                    throw AcidScopeWebSocketError.decodingFailed(String(describing: error))
                }
                continuation.yield(event)
            } catch {
                let closedAlready = stateLock.withLock { () -> Bool in
                    if isClosed { return true }
                    isClosed = true
                    readTask = nil
                    return false
                }
                if !closedAlready {
                    if Task.isCancelled {
                        continuation.finish()
                    } else if let mapped = Self.mapTermination(
                        closeCode: task.closeCode,
                        closeReason: task.closeReason,
                        response: task.response,
                        error: error
                    ) {
                        continuation.finish(throwing: mapped)
                    } else {
                        continuation.finish()
                    }
                }
                return
            }
        }
        continuation.finish()
    }

    static func mapTermination(
        closeCode: URLSessionWebSocketTask.CloseCode,
        closeReason: Data?,
        response: URLResponse?,
        error: Error
    ) -> Error? {
        if closeCode == .normalClosure {
            return nil
        }
        if closeCode != .invalid {
            let reason = closeReason.flatMap { data in
                let text = String(data: data, encoding: .utf8)
                return text?.isEmpty == false ? text : nil
            }
            return AcidScopeWebSocketError.connectionClosed(code: closeCode.rawValue, reason: reason)
        }
        if let http = response as? HTTPURLResponse, http.statusCode == 401 {
            return AcidScopeWebSocketError.unauthorized
        }
        if let wsError = error as? AcidScopeWebSocketError {
            return wsError
        }
        return AcidScopeWebSocketError.connectionFailed(error.localizedDescription)
    }

    private func mapError(_ error: Error) -> Error {
        Self.mapTermination(
            closeCode: task.closeCode,
            closeReason: task.closeReason,
            response: task.response,
            error: error
        ) ?? AcidScopeWebSocketError.connectionClosed(code: URLSessionWebSocketTask.CloseCode.normalClosure.rawValue, reason: nil)
    }
}

public extension AcidScopeAPIClient {
    func connectWebSocket() async throws -> any AcidScopeWebSocketConnection {
        let transport = URLSessionAcidScopeWebSocketTransport(session: session)
        return try await transport.connect(to: try webSocketURL(), bearerToken: bearerToken)
    }
}
#endif
