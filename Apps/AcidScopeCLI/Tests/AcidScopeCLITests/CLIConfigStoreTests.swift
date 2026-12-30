import Foundation
import Testing
@testable import AcidScopeCLICore

struct CLIConfigStoreTests {
    @Test func resolvesPlatformSpecificConfigPaths() {
        let home = URL(fileURLWithPath: "/home/alex", isDirectory: true)

        let macDefault = CLIConfigPaths.resolve(platform: .macOS, environment: [:], homeDirectory: home)
        let expectedMacDefault = home
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("acidscope", isDirectory: true)
            .standardizedFileURL
        #expect(macDefault.configDirectory.standardizedFileURL == expectedMacDefault)
        #expect(macDefault.configFile.lastPathComponent == "config.json")
        #expect(macDefault.localTokenFile.lastPathComponent == "local.token")

        let linuxXDG = CLIConfigPaths.resolve(
            platform: .linux,
            environment: ["XDG_CONFIG_HOME": "/tmp/custom-xdg"],
            homeDirectory: home
        )
        let expectedLinuxXDG = URL(fileURLWithPath: "/tmp/custom-xdg", isDirectory: true)
            .appendingPathComponent("acidscope", isDirectory: true)
            .standardizedFileURL
        #expect(linuxXDG.configDirectory.standardizedFileURL == expectedLinuxXDG)

        let winAppData = CLIConfigPaths.resolve(
            platform: .windows,
            environment: ["APPDATA": "/Users/alex/AppData/Roaming"],
            homeDirectory: home
        )
        #expect(winAppData.configDirectory.lastPathComponent == "AcidScope")
        #expect(winAppData.configFile.lastPathComponent == "config.json")
        #expect(winAppData.localTokenFile.lastPathComponent == "local.token")

        let winFallback = CLIConfigPaths.resolve(platform: .windows, environment: [:], homeDirectory: home)
        let expectedWinFallback = home
            .appendingPathComponent("AppData", isDirectory: true)
            .appendingPathComponent("Roaming", isDirectory: true)
            .appendingPathComponent("AcidScope", isDirectory: true)
            .standardizedFileURL
        #expect(winFallback.configDirectory.standardizedFileURL == expectedWinFallback)
    }

    @Test func normalizesHostURLsAndDetectsLoopback() throws {
        #expect(try HostURLNormalizer.normalize("192.168.1.10").absoluteString == "http://192.168.1.10:8765")
        #expect(try HostURLNormalizer.normalize("http://studio.local").absoluteString == "http://studio.local:8765")
        #expect(try HostURLNormalizer.normalize("192.168.1.10:9000").absoluteString == "http://192.168.1.10:9000")
        #expect(try HostURLNormalizer.normalize("https://studio.local").absoluteString == "https://studio.local")
        #expect(try HostURLNormalizer.normalize("https://studio.local:8443").absoluteString == "https://studio.local:8443")
        #expect(try HostURLNormalizer.normalize("[::1]:8765").absoluteString == "http://[::1]:8765")

        #expect(HostURLNormalizer.isLoopback(URL(string: "http://127.0.0.1:8765")!) == true)
        #expect(HostURLNormalizer.isLoopback(URL(string: "http://localhost:8765")!) == true)
        #expect(HostURLNormalizer.isLoopback(URL(string: "http://[::1]:8765")!) == true)
        #expect(HostURLNormalizer.isLoopback(URL(string: "http://192.168.1.10:8765")!) == false)

        #expect(throws: CLIConfigError.self) {
            _ = try HostURLNormalizer.normalize("   ")
        }
        #expect(throws: CLIConfigError.self) {
            _ = try HostURLNormalizer.normalize("ftp://example.com:21")
        }
        #expect(throws: CLIConfigError.self) {
            _ = try HostURLNormalizer.normalize("192.168.1.10:0")
        }
    }

    @Test func savesAndLoadsConfigWithSecurePermissionsAndPrecedence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-cli-cfg-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = CLIConfigPaths(
            configDirectory: tempDir,
            configFile: tempDir.appendingPathComponent("config.json"),
            localTokenFile: tempDir.appendingPathComponent("local.token")
        )
        let store = CLIConfigStore(paths: paths)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try Data("local-secret-token\n".utf8).write(to: paths.localTokenFile)

        let now = Date(timeIntervalSince1970: 1_734_738_000)
        var config = CLIConfigFile(
            defaultProfile: "studio",
            profiles: [
                "studio": CLIProfile(
                    name: "studio",
                    baseURL: "http://192.168.1.50:8765",
                    token: "studio-token",
                    serverId: "srv-studio",
                    serverName: "Studio Mac",
                    clientId: "cli-1",
                    pairedAt: now
                )
            ]
        )
        try store.saveConfig(config)
        let reloaded = try store.loadConfig()
        #expect(reloaded == config)

        #if !os(Windows)
        let attrs = try FileManager.default.attributesOfItem(atPath: paths.configFile.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
        #endif

        // Precedence 1: Explicit --host + --token beats profile & env
        let explicit = try ConnectionResolver.resolve(
            hostFlag: "10.0.0.5:9001",
            profileFlag: "studio",
            tokenFlag: "flag-tok",
            configStore: store,
            environment: ["ACIDSCOPE_URL": "http://10.0.0.9:8765", "ACIDSCOPE_TOKEN": "env-tok"]
        )
        #expect(explicit.baseURL.absoluteString == "http://10.0.0.5:9001")
        #expect(explicit.bearerToken == "flag-tok")

        // Precedence 2: --profile beats env URL
        let profileRes = try ConnectionResolver.resolve(
            hostFlag: nil,
            profileFlag: "studio",
            tokenFlag: nil,
            configStore: store,
            environment: ["ACIDSCOPE_URL": "http://10.0.0.9:8765"]
        )
        #expect(profileRes.baseURL.absoluteString == "http://192.168.1.50:8765")
        #expect(profileRes.bearerToken == "studio-token")

        // Precedence 3: Env URL beats default profile
        let envRes = try ConnectionResolver.resolve(
            hostFlag: nil,
            profileFlag: nil,
            tokenFlag: nil,
            configStore: store,
            environment: ["ACIDSCOPE_URL": "http://127.0.0.1:8765"]
        )
        #expect(envRes.baseURL.absoluteString == "http://127.0.0.1:8765")
        #expect(envRes.bearerToken == "local-secret-token")

        // Precedence 4: Default profile
        let defRes = try ConnectionResolver.resolve(
            hostFlag: nil,
            profileFlag: nil,
            tokenFlag: nil,
            configStore: store,
            environment: [:]
        )
        #expect(defRes.baseURL.absoluteString == "http://192.168.1.50:8765")
        #expect(defRes.bearerToken == "studio-token")

        // Precedence 5: Zero-config localhost fallback + auto-loaded local.token
        config.defaultProfile = nil
        try store.saveConfig(config)
        let localRes = try ConnectionResolver.resolve(
            hostFlag: nil,
            profileFlag: nil,
            tokenFlag: nil,
            configStore: store,
            environment: [:]
        )
        #expect(localRes.baseURL.absoluteString == "http://127.0.0.1:8765")
        #expect(localRes.bearerToken == "local-secret-token")

        // Missing profile throws clearly
        #expect(throws: CLIConfigError.profileNotFound("missing")) {
            _ = try ConnectionResolver.resolve(
                hostFlag: nil,
                profileFlag: "missing",
                tokenFlag: nil,
                configStore: store,
                environment: [:]
            )
        }
    }
}
