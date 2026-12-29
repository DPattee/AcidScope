import AcidScopeProtocol
import Foundation
import Security

/// File-backed `LocalAuthTokenStore` persisting the local CLI/WidgetKit bearer token
/// in the shared App Group container (`widget-auth.json`) when available and mirroring
/// the raw token to `~/.config/acidscope/local.token` with `0600` file permissions.
public actor FileLocalAuthTokenStore: LocalAuthTokenStore {
    private struct WidgetAuthPayload: Codable, Sendable {
        let token: String
        let port: UInt16
        let updatedAt: Date
    }

    public nonisolated let localTokenURL: URL
    public nonisolated let appGroupDirectory: URL?

    private var cachedToken: String?
    private let encoder = AcidScopeJSONCodec.makeEncoder()
    private let decoder = AcidScopeJSONCodec.makeDecoder()

    public init(
        localTokenURL: URL? = nil,
        appGroupDirectory: URL? = nil
    ) {
        if let localTokenURL {
            self.localTokenURL = localTokenURL
        } else {
            let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
            let baseDir: URL
            if let xdg, !xdg.isEmpty {
                baseDir = URL(fileURLWithPath: xdg, isDirectory: true)
            } else {
                baseDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true)
            }
            self.localTokenURL = baseDir
                .appendingPathComponent("acidscope", isDirectory: true)
                .appendingPathComponent("local.token", isDirectory: false)
        }

        if let appGroupDirectory {
            self.appGroupDirectory = appGroupDirectory
        } else {
            self.appGroupDirectory = Self.defaultAppGroupDirectory()
        }
    }

    public func loadOrCreateLocalToken(port: UInt16) async throws -> String {
        if let existing = readExistingToken(), !existing.isEmpty {
            cachedToken = existing
            try writeTokenFiles(token: existing, port: port)
            return existing
        }
        return try await rotateToken(port: port)
    }

    public func currentToken() async -> String? {
        if let cachedToken, !cachedToken.isEmpty {
            return cachedToken
        }
        let token = readExistingToken()
        cachedToken = token
        return token
    }

    public func rotateToken(port: UInt16) async throws -> String {
        let token = Self.generateSecureToken()
        cachedToken = token
        try writeTokenFiles(token: token, port: port)
        return token
    }

    public static func generateSecureToken(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed with status \(status)")
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func readExistingToken() -> String? {
        if let raw = try? String(contentsOf: localTokenURL, encoding: .utf8) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        if let widgetAuthURL = appGroupDirectory?.appendingPathComponent("widget-auth.json"),
           let data = try? Data(contentsOf: widgetAuthURL),
           let payload = try? decoder.decode(WidgetAuthPayload.self, from: data),
           !payload.token.isEmpty {
            return payload.token
        }
        return nil
    }

    private func writeTokenFiles(token: String, port: UInt16) throws {
        let fm = FileManager.default
        let tokenDir = localTokenURL.deletingLastPathComponent()
        try fm.createDirectory(at: tokenDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tokenDir.path)

        let rawData = Data((token + "\n").utf8)
        try Self.writeFileAtomically(data: rawData, to: localTokenURL, permissions: 0o600)

        if let appGroupDirectory {
            try? fm.createDirectory(at: appGroupDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let widgetAuthURL = appGroupDirectory.appendingPathComponent("widget-auth.json")
            let payload = WidgetAuthPayload(token: token, port: port, updatedAt: Date())
            if let encoded = try? encoder.encode(payload) {
                try? Self.writeFileAtomically(data: encoded, to: widgetAuthURL, permissions: 0o600)
            }
        }
    }

    static func writeFileAtomically(data: Data, to url: URL, permissions: Int) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        var movedToTarget = false
        defer {
            if !movedToTarget {
                try? fm.removeItem(at: tempURL)
            }
        }
        try data.write(to: tempURL, options: [])
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: tempURL.path)
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: url)
        }
        movedToTarget = true
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    static func appGroupCandidates(entitlementGroups: [String], teamIdentifierPrefix: String?) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        func appendCandidate(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("$(") else { return }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }

        for group in entitlementGroups {
            appendCandidate(group)
        }

        if let prefix = teamIdentifierPrefix?.trimmingCharacters(in: .whitespacesAndNewlines),
           !prefix.isEmpty,
           !prefix.contains("$(") {
            let normalizedPrefix = prefix.hasSuffix(".") ? prefix : "\(prefix)."
            appendCandidate("\(normalizedPrefix)com.acidscope.shared")
        }

        appendCandidate("group.com.acidscope.shared")
        return result
    }

    private static func currentAppGroupEntitlements() -> [String] {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode else {
            return []
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess, let staticCode else {
            return []
        }
        var infoCF: CFDictionary?
        let status = SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &infoCF
        )
        guard status == errSecSuccess,
              let info = infoCF as? [String: Any],
              let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String] else {
            return []
        }
        return groups
    }

    private static func defaultAppGroupDirectory() -> URL? {
        let entitlementsPrefix = Bundle.main.object(forInfoDictionaryKey: "TeamIdentifierPrefix") as? String
        let candidates = appGroupCandidates(
            entitlementGroups: currentAppGroupEntitlements(),
            teamIdentifierPrefix: entitlementsPrefix
        )
        for groupID in candidates {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
                return url
            }
        }
        return nil
    }
}
