import Foundation

struct DiscoveredHost: Equatable, Identifiable, Sendable {
    let id: String
    let serviceName: String
    var serverId: String?
    var apiVersion: Int?
    var resolvedHost: String?
    var resolvedPort: UInt16?
    var isResolving: Bool
    var lastSeenAt: Date

    init(
        id: String? = nil,
        serviceName: String,
        serverId: String? = nil,
        apiVersion: Int? = nil,
        resolvedHost: String? = nil,
        resolvedPort: UInt16? = nil,
        isResolving: Bool = true,
        lastSeenAt: Date = Date()
    ) {
        self.id = id ?? serverId ?? serviceName
        self.serviceName = serviceName
        self.serverId = serverId
        self.apiVersion = apiVersion
        self.resolvedHost = resolvedHost
        self.resolvedPort = resolvedPort
        self.isResolving = isResolving
        self.lastSeenAt = lastSeenAt
    }

    var displayAddress: String? {
        guard let resolvedHost, let resolvedPort else { return nil }
        if resolvedHost.contains(":") && !resolvedHost.hasPrefix("[") {
            return "[\(resolvedHost)]:\(resolvedPort)"
        }
        return "\(resolvedHost):\(resolvedPort)"
    }

    var baseURL: URL? {
        guard let resolvedHost, let resolvedPort else { return nil }
        var components = URLComponents()
        components.scheme = "http"
        components.host = resolvedHost
        components.port = Int(resolvedPort)
        return components.url
    }
}
