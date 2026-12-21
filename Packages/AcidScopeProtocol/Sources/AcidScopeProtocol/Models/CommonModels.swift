import Foundation

/// Unauthenticated liveness & server metadata response from `GET /api/v1/health`.
public struct HealthResponse: Codable, Equatable, Sendable {
    public let serverId: String
    public let serverName: String
    public let version: String
    public let apiVersion: Int
    public let authRequired: Bool

    public init(
        serverId: String,
        serverName: String,
        version: String,
        apiVersion: Int = AcidScopeBonjourConstants.apiVersion,
        authRequired: Bool = true
    ) {
        self.serverId = serverId
        self.serverName = serverName
        self.version = version
        self.apiVersion = apiVersion
        self.authRequired = authRequired
    }
}

/// Standard structured error envelope returned by the AcidScope REST API.
public struct APIErrorResponse: Codable, Equatable, Sendable {
    public let error: String
    public let code: String?
    public let message: String?

    public init(error: String, code: String? = nil, message: String? = nil) {
        self.error = error
        self.code = code
        self.message = message
    }
}

/// Preset transition style when switching `.milk` presets.
public enum TransitionType: String, Codable, Equatable, Sendable {
    case soft
    case hard
}
