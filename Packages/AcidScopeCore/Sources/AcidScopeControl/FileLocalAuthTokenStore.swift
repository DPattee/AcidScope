import AcidScopeProtocol
import Foundation
import Security

/// File-backed `LocalAuthTokenStore` persisting the local CLI/WidgetKit bearer token
/// in the shared App Group container (`widget-auth.json`) when available and mirroring
/// the raw token to `~/.config/acidscope/local.token` with `0600` file permissions.
public actor FileLocalAuthTokenStore: LocalAuthTokenStore {
    public nonisolated let localTokenURL: URL
    public nonisolated let appGroupDirectory: URL?

    private var cachedToken: String?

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
        } else if Bundle.main.bundlePath.hasSuffix(".app") {
            self.appGroupDirectory = AcidScopeAppGroupConstants.defaultContainerURL()
        } else {
            self.appGroupDirectory = nil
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
        if let appGroupDirectory,
           let payload = WidgetAppGroupStorage(containerURL: appGroupDirectory).readAuth(),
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
            let payload = WidgetAuthConfig(token: token, port: port, updatedAt: Date())
            try? WidgetAppGroupStorage(containerURL: appGroupDirectory).writeAuth(payload)
        }
    }

    static func writeFileAtomically(data: Data, to url: URL, permissions: Int) throws {
        try WidgetAppGroupStorage.writeFileAtomically(data: data, to: url, permissions: permissions)
    }

    static func appGroupCandidates(entitlementGroups: [String], teamIdentifierPrefix: String?) -> [String] {
        AcidScopeAppGroupConstants.appGroupCandidates(
            entitlementGroups: entitlementGroups,
            teamIdentifierPrefix: teamIdentifierPrefix
        )
    }
}
