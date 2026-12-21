import Foundation

public enum ClientType: String, Codable, Equatable, Sendable {
    case ios
    case cli
    case widget
    case mac
}

public struct PairingRequest: Codable, Equatable, Sendable {
    public let pin: String
    public let clientName: String
    public let clientType: ClientType

    public init(pin: String, clientName: String, clientType: ClientType) {
        self.pin = pin
        self.clientName = clientName
        self.clientType = clientType
    }
}

public struct PairingResponse: Codable, Equatable, Sendable {
    public let clientId: String
    public let token: String
    public let serverId: String
    public let serverName: String

    public init(clientId: String, token: String, serverId: String, serverName: String) {
        self.clientId = clientId
        self.token = token
        self.serverId = serverId
        self.serverName = serverName
    }
}

public struct ClientInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: String { clientId }
    public let clientId: String
    public let clientName: String
    public let clientType: ClientType
    public let createdAt: Date
    public let lastSeenAt: Date

    public init(
        clientId: String,
        clientName: String,
        clientType: ClientType,
        createdAt: Date,
        lastSeenAt: Date
    ) {
        self.clientId = clientId
        self.clientName = clientName
        self.clientType = clientType
        self.createdAt = createdAt
        self.lastSeenAt = lastSeenAt
    }
}
