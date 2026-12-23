import AcidScopeProtocol
import Foundation

public enum AuthError: Error, Equatable, Sendable {
    case pairingInactive
    case pinExpired
    case invalidPin(remainingAttempts: Int)
    case tooManyAttempts
    case invalidClientName
    case unavailable(String)
}

public enum AuthenticatedClient: Equatable, Sendable {
    case local
    case paired(ClientInfo)

    public var clientId: String? {
        switch self {
        case .local: return nil
        case .paired(let info): return info.clientId
        }
    }
}

/// Abstracts authentication & pairing for `ControlAPIServer` so Slice 4A can run
/// in localhost-only mode before Slice 4B introduces `AuthManager` and Bonjour.
public protocol ControlAuthProvider: Sendable {
    var authRequired: Bool { get }
    func authenticate(bearerToken: String, isLoopback: Bool) async -> AuthenticatedClient?
    func pair(request: PairingRequest) async throws -> PairingResponse
    func listClients() async -> [ClientInfo]
    func revokeClient(id: String) async -> Bool
}

public extension ControlAuthProvider {
    func authenticate(bearerToken: String) async -> AuthenticatedClient? {
        await authenticate(bearerToken: bearerToken, isLoopback: true)
    }
}

/// Default Slice 4A auth provider used when full PIN/Bearer authentication is not yet wired.
public struct LocalDevelopmentAuthProvider: ControlAuthProvider {
    public nonisolated var authRequired: Bool { false }

    public init() {}

    public func authenticate(bearerToken: String, isLoopback: Bool) async -> AuthenticatedClient? {
        .local
    }

    public func pair(request: PairingRequest) async throws -> PairingResponse {
        throw AuthError.unavailable("Device pairing is not enabled.")
    }

    public func listClients() async -> [ClientInfo] {
        []
    }

    public func revokeClient(id: String) async -> Bool {
        false
    }
}
