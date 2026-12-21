import Foundation

/// Abstraction isolating local CLI/WidgetKit bearer token storage across App Group and `~/.config/acidscope/`.
public protocol LocalAuthTokenStore: Sendable {
    func loadOrCreateLocalToken(port: UInt16) async throws -> String
    func currentToken() async -> String?
    func rotateToken(port: UInt16) async throws -> String
}
