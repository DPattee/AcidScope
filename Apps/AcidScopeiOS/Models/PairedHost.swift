import AcidScopeProtocol
import Foundation

struct PairedHost: Codable, Equatable, Identifiable, Hashable, Sendable {
    let id: String
    var serverName: String
    var scheme: String
    var host: String
    var port: UInt16
    var clientId: String
    var pairedAt: Date
    var lastConnectedAt: Date?
    var isManual: Bool

    init(
        id: String,
        serverName: String,
        scheme: String = "http",
        host: String,
        port: UInt16 = AcidScopeBonjourConstants.defaultPort,
        clientId: String,
        pairedAt: Date = Date(),
        lastConnectedAt: Date? = nil,
        isManual: Bool = false
    ) {
        self.id = id
        self.serverName = serverName
        self.scheme = scheme
        self.host = host
        self.port = port
        self.clientId = clientId
        self.pairedAt = pairedAt
        self.lastConnectedAt = lastConnectedAt
        self.isManual = isManual
    }

    var baseURL: URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = Int(port)
        return components.url
    }

    var displayAddress: String {
        if host.contains(":") && !host.hasPrefix("[") {
            return "[\(host)]:\(port)"
        }
        return "\(host):\(port)"
    }
}

struct ParsedHostEndpoint: Equatable, Sendable {
    let scheme: String
    let host: String
    let port: UInt16

    var baseURL: URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = Int(port)
        return components.url
    }

    var displayAddress: String {
        if host.contains(":") && !host.hasPrefix("[") {
            return "[\(host)]:\(port)"
        }
        return "\(host):\(port)"
    }
}

enum ManualHostParser {
    static func parse(
        _ input: String,
        defaultPort: UInt16 = AcidScopeBonjourConstants.defaultPort
    ) -> ParsedHostEndpoint? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let hasExplicitScheme = trimmed.contains("://")
        let candidate = hasExplicitScheme ? trimmed : "http://\(trimmed)"

        guard let components = URLComponents(string: candidate),
              let rawScheme = components.scheme?.lowercased(),
              rawScheme == "http" || rawScheme == "https",
              let rawHost = components.host else {
            return nil
        }

        let normalizedHost = rawHost
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalizedHost.isEmpty,
              !normalizedHost.contains(where: { $0.isWhitespace }) else {
            return nil
        }

        let port: UInt16
        if let explicitPort = components.port {
            guard explicitPort >= 1, explicitPort <= Int(UInt16.max) else {
                return nil
            }
            port = UInt16(explicitPort)
        } else if hasExplicitScheme,
                  let portInString = extractExplicitPort(from: trimmed),
                  portInString == 0 || portInString > Int(UInt16.max) {
            return nil
        } else if !hasExplicitScheme,
                  let portInString = extractExplicitPort(from: trimmed),
                  portInString == 0 || portInString > Int(UInt16.max) {
            return nil
        } else {
            port = defaultPort
        }

        return ParsedHostEndpoint(scheme: rawScheme, host: normalizedHost, port: port)
    }

    private static func extractExplicitPort(from raw: String) -> Int? {
        var remainder = raw
        if let schemeRange = remainder.range(of: "://") {
            remainder = String(remainder[schemeRange.upperBound...])
        }
        if let slashIndex = remainder.firstIndex(of: "/") {
            remainder = String(remainder[..<slashIndex])
        }
        if remainder.hasPrefix("[") {
            guard let closeBracket = remainder.firstIndex(of: "]") else { return nil }
            let afterBracket = remainder[remainder.index(after: closeBracket)...]
            guard afterBracket.hasPrefix(":") else { return nil }
            return Int(afterBracket.dropFirst())
        }
        guard let colonIndex = remainder.lastIndex(of: ":"),
              remainder.firstIndex(of: ":") == colonIndex else {
            return nil
        }
        return Int(remainder[remainder.index(after: colonIndex)...])
    }
}
