import Foundation

/// Bonjour/mDNS discovery constants and pairing URL helpers for AcidScope.
public enum AcidScopeBonjourConstants: Sendable {
    public static let serviceType = "_acidscope._tcp"
    public static let apiVersion = 1
    public static let defaultPort: UInt16 = 8765
    public static let apiBasePath = "/api/v1"
    public static let webSocketPath = "/api/v1/ws"
    public static let authScheme = "bearer"
    public static let pairingScheme = "acidscope"
    public static let pairingHost = "pair"

    public enum TXTRecordKey: Sendable {
        public static let version = "ver"
        public static let serverId = "id"
        public static let webSocketPath = "ws"
        public static let auth = "auth"
    }

    /// Builds a standard TXT record dictionary for Bonjour advertisement.
    public static func makeTXTRecord(serverId: String) -> [String: String] {
        [
            TXTRecordKey.version: String(apiVersion),
            TXTRecordKey.serverId: serverId,
            TXTRecordKey.webSocketPath: webSocketPath,
            TXTRecordKey.auth: authScheme
        ]
    }
}

/// Parsed representation of a QR pairing URI:
/// `acidscope://pair?id=<uuid>&host=<ip>&port=8765&pin=<6-digit>`
public struct AcidScopePairingURL: Equatable, Sendable {
    public let serverId: String
    public let host: String
    public let port: UInt16
    public let pin: String

    public init(serverId: String, host: String, port: UInt16 = AcidScopeBonjourConstants.defaultPort, pin: String) {
        self.serverId = serverId
        self.host = host
        self.port = port
        self.pin = pin
    }

    public var baseURL: URL? {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, port > 0 else { return nil }
        var normalizedHost = trimmedHost
        if normalizedHost.hasPrefix("["), normalizedHost.hasSuffix("]") {
            normalizedHost = String(normalizedHost.dropFirst().dropLast())
        }
        if normalizedHost.contains(":") {
            return URL(string: "http://[\(normalizedHost)]:\(port)")
        }
        var components = URLComponents()
        components.scheme = "http"
        components.host = normalizedHost
        components.port = Int(port)
        return components.url
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = AcidScopeBonjourConstants.pairingScheme
        components.host = AcidScopeBonjourConstants.pairingHost
        components.queryItems = [
            URLQueryItem(name: "id", value: serverId),
            URLQueryItem(name: "host", value: host),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "pin", value: pin)
        ]
        guard let url = components.url else {
            preconditionFailure("Failed to construct AcidScope pairing URL")
        }
        return url
    }

    public static func parse(_ url: URL) -> AcidScopePairingURL? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == AcidScopeBonjourConstants.pairingScheme,
              components.host?.lowercased() == AcidScopeBonjourConstants.pairingHost,
              let items = components.queryItems else {
            return nil
        }

        var map: [String: String] = [:]
        for item in items {
            if let value = item.value {
                map[item.name] = value
            }
        }

        guard let serverId = map["id"], !serverId.isEmpty,
              let host = map["host"], !host.isEmpty,
              let portString = map["port"], let port = UInt16(portString), port > 0,
              let pin = map["pin"], pin.count == 6, pin.allSatisfy(\.isNumber) else {
            return nil
        }

        return AcidScopePairingURL(serverId: serverId, host: host, port: port, pin: pin)
    }

    public static func parse(_ string: String) -> AcidScopePairingURL? {
        guard let url = URL(string: string) else { return nil }
        return parse(url)
    }
}

/// Discovered AcidScope host metadata returned by Bonjour (`NWBrowser`) or mDNS queries.
public struct DiscoveredAcidScopeHost: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let host: String
    public let port: UInt16
    public let serverId: String?
    public let apiVersion: Int?
    public let webSocketPath: String
    public let authScheme: String?
    public let addresses: [String]

    public init(
        name: String,
        host: String,
        port: UInt16 = AcidScopeBonjourConstants.defaultPort,
        serverId: String? = nil,
        apiVersion: Int? = AcidScopeBonjourConstants.apiVersion,
        webSocketPath: String = AcidScopeBonjourConstants.webSocketPath,
        authScheme: String? = AcidScopeBonjourConstants.authScheme,
        addresses: [String] = []
    ) {
        self.name = name
        self.host = host
        self.port = port
        self.serverId = serverId
        self.apiVersion = apiVersion
        self.webSocketPath = webSocketPath
        self.authScheme = authScheme
        self.addresses = addresses
    }

    public var baseURL: URL? {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, port > 0 else { return nil }
        var normalizedHost = trimmedHost
        if normalizedHost.hasPrefix("["), normalizedHost.hasSuffix("]") {
            normalizedHost = String(normalizedHost.dropFirst().dropLast())
        }
        if normalizedHost.contains(":") {
            return URL(string: "http://[\(normalizedHost)]:\(port)")
        }
        var components = URLComponents()
        components.scheme = "http"
        components.host = normalizedHost
        components.port = Int(port)
        return components.url
    }
}
