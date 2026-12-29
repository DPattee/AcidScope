import AcidScopeProtocol
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public enum CLIPlatform: Equatable, Sendable {
    case macOS
    case linux
    case windows

    public static var current: CLIPlatform {
        #if os(Windows)
        return .windows
        #elseif os(macOS)
        return .macOS
        #else
        return .linux
        #endif
    }
}

public struct CLIConfigPaths: Equatable, Sendable {
    public let configDirectory: URL
    public let configFile: URL
    public let localTokenFile: URL

    public init(configDirectory: URL, configFile: URL, localTokenFile: URL) {
        self.configDirectory = configDirectory
        self.configFile = configFile
        self.localTokenFile = localTokenFile
    }

    public static func resolve(
        platform: CLIPlatform = .current,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> CLIConfigPaths {
        let dir: URL
        switch platform {
        case .windows:
            if let appData = environment["APPDATA"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !appData.isEmpty {
                dir = URL(fileURLWithPath: appData, isDirectory: true)
                    .appendingPathComponent("AcidScope", isDirectory: true)
            } else {
                dir = homeDirectory
                    .appendingPathComponent("AppData", isDirectory: true)
                    .appendingPathComponent("Roaming", isDirectory: true)
                    .appendingPathComponent("AcidScope", isDirectory: true)
            }
        case .macOS, .linux:
            if let xdg = environment["XDG_CONFIG_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !xdg.isEmpty {
                dir = URL(fileURLWithPath: xdg, isDirectory: true)
                    .appendingPathComponent("acidscope", isDirectory: true)
            } else {
                dir = homeDirectory
                    .appendingPathComponent(".config", isDirectory: true)
                    .appendingPathComponent("acidscope", isDirectory: true)
            }
        }
        return CLIConfigPaths(
            configDirectory: dir,
            configFile: dir.appendingPathComponent("config.json", isDirectory: false),
            localTokenFile: dir.appendingPathComponent("local.token", isDirectory: false)
        )
    }
}

public struct CLIProfile: Codable, Equatable, Sendable {
    public let name: String
    public let baseURL: String
    public let token: String
    public let serverId: String?
    public let serverName: String?
    public let clientId: String?
    public let pairedAt: Date

    public init(
        name: String,
        baseURL: String,
        token: String,
        serverId: String? = nil,
        serverName: String? = nil,
        clientId: String? = nil,
        pairedAt: Date = Date()
    ) {
        self.name = name
        self.baseURL = baseURL
        self.token = token
        self.serverId = serverId
        self.serverName = serverName
        self.clientId = clientId
        self.pairedAt = pairedAt
    }
}

public struct CLIConfigFile: Codable, Equatable, Sendable {
    public var version: Int
    public var defaultProfile: String?
    public var profiles: [String: CLIProfile]

    public init(
        version: Int = 1,
        defaultProfile: String? = nil,
        profiles: [String: CLIProfile] = [:]
    ) {
        self.version = version
        self.defaultProfile = defaultProfile
        self.profiles = profiles
    }
}

public enum CLIConfigError: Error, Equatable, LocalizedError, Sendable {
    case invalidHost(String)
    case profileNotFound(String)
    case configCorrupted(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidHost(let raw):
            return "Invalid host or URL: '\(raw)'. Expected e.g. 192.168.1.10:8765 or http://host:port."
        case .profileNotFound(let name):
            return "Profile '\(name)' not found. Run 'acidscope pair' or 'acidscope profile list'."
        case .configCorrupted(let message):
            return "Failed to parse CLI config file: \(message)"
        case .ioFailed(let message):
            return "Config I/O error: \(message)"
        }
    }
}

public struct CLIConfigStore: Sendable {
    public let paths: CLIConfigPaths

    public init(paths: CLIConfigPaths = .resolve()) {
        self.paths = paths
    }

    public func loadConfig() throws -> CLIConfigFile {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.configFile.path) else {
            return CLIConfigFile()
        }
        let data: Data
        do {
            data = try Data(contentsOf: paths.configFile)
        } catch {
            throw CLIConfigError.ioFailed("Could not read \(paths.configFile.path): \(error.localizedDescription)")
        }
        do {
            return try AcidScopeJSONCodec.makeDecoder().decode(CLIConfigFile.self, from: data)
        } catch {
            throw CLIConfigError.configCorrupted(String(describing: error))
        }
    }

    public func saveConfig(_ config: CLIConfigFile) throws {
        let fm = FileManager.default
        let dir = paths.configDirectory
        let tempURL = dir.appendingPathComponent(".config.\(UUID().uuidString).tmp")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            #if !os(Windows)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            #endif
            let encoder = AcidScopeJSONCodec.makeEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            try data.write(to: tempURL, options: [])
            #if !os(Windows)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
            if rename(tempURL.path, paths.configFile.path) != 0 {
                let code = errno
                try? fm.removeItem(at: tempURL)
                throw CLIConfigError.ioFailed("rename failed with errno \(code)")
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.configFile.path)
            #else
            if fm.fileExists(atPath: paths.configFile.path) {
                _ = try fm.replaceItemAt(paths.configFile, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: paths.configFile)
            }
            #endif
        } catch let configError as CLIConfigError {
            try? fm.removeItem(at: tempURL)
            throw configError
        } catch {
            try? fm.removeItem(at: tempURL)
            throw CLIConfigError.ioFailed("Could not write \(paths.configFile.path): \(error.localizedDescription)")
        }
    }

    public func loadLocalToken() -> String? {
        guard let raw = try? String(contentsOf: paths.localTokenFile, encoding: .utf8) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func defaultProfileName(forHost host: String, serverName: String?) -> String {
        if let serverName, !serverName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return AcidScopeSlug.make(from: serverName, fallback: host)
        }
        return AcidScopeSlug.make(from: host, fallback: "default")
    }
}

public enum HostURLNormalizer: Sendable {
    public static func normalize(_ raw: String, defaultPort: UInt16 = AcidScopeBonjourConstants.defaultPort) throws -> URL {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CLIConfigError.invalidHost(raw)
        }

        if !trimmed.contains("://") {
            trimmed = "http://\(trimmed)"
        }

        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            throw CLIConfigError.invalidHost(raw)
        }

        components.scheme = scheme
        if let port = components.port {
            guard (1...65535).contains(port) else {
                throw CLIConfigError.invalidHost(raw)
            }
        } else if scheme == "http" {
            components.port = Int(defaultPort)
        }
        guard let url = components.url else {
            throw CLIConfigError.invalidHost(raw)
        }
        return url
    }

    public static func isLoopback(_ url: URL) -> Bool {
        guard let rawHost = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawHost.isEmpty else {
            return false
        }
        let host = (rawHost.hasPrefix("[") && rawHost.hasSuffix("]"))
            ? String(rawHost.dropFirst().dropLast())
            : rawHost
        if host == "localhost" || host == "::1" || host == "0:0:0:0:0:0:0:1" {
            return true
        }
        if host.hasPrefix("127.") {
            return true
        }
        return false
    }
}

public struct ResolvedConnection: Equatable, Sendable {
    public let baseURL: URL
    public let bearerToken: String?
    public let sourceDescription: String

    public init(baseURL: URL, bearerToken: String?, sourceDescription: String) {
        self.baseURL = baseURL
        self.bearerToken = bearerToken
        self.sourceDescription = sourceDescription
    }
}

/// Resolves target host URL and bearer token with deterministic precedence:
/// 1. Explicit `--host` / `--token` flags
/// 2. Explicit `--profile` flag
/// 3. Environment variables (`ACIDSCOPE_URL` / `ACIDSCOPE_HOST`, `ACIDSCOPE_TOKEN`, `ACIDSCOPE_PROFILE`)
/// 4. Default profile in `config.json`
/// 5. Zero-config `http://127.0.0.1:8765` + auto-loaded `local.token`
public enum ConnectionResolver: Sendable {
    public static func resolve(
        hostFlag: String?,
        profileFlag: String?,
        tokenFlag: String?,
        configStore: CLIConfigStore,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> ResolvedConnection {
        let explicitHost = nonEmpty(hostFlag)
        let explicitProfile = nonEmpty(profileFlag)
        let explicitToken = nonEmpty(tokenFlag)
        let envURL = nonEmpty(environment["ACIDSCOPE_URL"]) ?? nonEmpty(environment["ACIDSCOPE_HOST"])
        let envToken = nonEmpty(environment["ACIDSCOPE_TOKEN"])
        let envProfile = nonEmpty(environment["ACIDSCOPE_PROFILE"])

        let baseURL: URL
        var token: String?
        let source: String

        if let explicitHost {
            baseURL = try HostURLNormalizer.normalize(explicitHost)
            token = explicitToken ?? envToken
            source = "--host"
        } else if let explicitProfile {
            let config = try configStore.loadConfig()
            guard let profile = config.profiles[explicitProfile] else {
                throw CLIConfigError.profileNotFound(explicitProfile)
            }
            baseURL = try HostURLNormalizer.normalize(profile.baseURL)
            token = explicitToken ?? nonEmpty(profile.token)
            source = "profile:\(explicitProfile)"
        } else if let envURL {
            baseURL = try HostURLNormalizer.normalize(envURL)
            token = explicitToken ?? envToken
            source = "env:ACIDSCOPE_URL"
        } else if let envProfile {
            let config = try configStore.loadConfig()
            guard let profile = config.profiles[envProfile] else {
                throw CLIConfigError.profileNotFound(envProfile)
            }
            baseURL = try HostURLNormalizer.normalize(profile.baseURL)
            token = explicitToken ?? envToken ?? nonEmpty(profile.token)
            source = "env:ACIDSCOPE_PROFILE:\(envProfile)"
        } else {
            let config = try configStore.loadConfig()
            if let defaultName = config.defaultProfile, let profile = config.profiles[defaultName] {
                baseURL = try HostURLNormalizer.normalize(profile.baseURL)
                token = explicitToken ?? envToken ?? nonEmpty(profile.token)
                source = "default-profile:\(defaultName)"
            } else {
                baseURL = try HostURLNormalizer.normalize("http://127.0.0.1:\(AcidScopeBonjourConstants.defaultPort)")
                token = explicitToken ?? envToken
                source = "localhost"
            }
        }

        if token == nil, HostURLNormalizer.isLoopback(baseURL) {
            token = configStore.loadLocalToken()
        }

        return ResolvedConnection(baseURL: baseURL, bearerToken: token, sourceDescription: source)
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
