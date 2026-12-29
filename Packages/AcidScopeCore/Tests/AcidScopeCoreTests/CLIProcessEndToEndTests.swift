import AcidScopeProtocol
import AcidScopeRender
import Foundation
import Testing
@testable import AcidScopeControl

/// End-to-end integration test invoking the real compiled `acidscope` CLI binary
/// against a live in-process `ControlAPIServer`, `AuthManager`, `WebSocketHub`, and `ProjectMOffscreenEngine`.
@MainActor
struct CLIProcessEndToEndTests {
    private static func findOrBuildCLIBinary() throws -> URL {
        if let override = ProcessInfo.processInfo.environment["ACIDSCOPE_CLI_BIN"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           FileManager.default.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }

        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AcidScopeCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // AcidScopeCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
        let cliPackage = packageRoot.appendingPathComponent("Apps/AcidScopeCLI", isDirectory: true)
        let debugURL = cliPackage.appendingPathComponent(".build/debug/acidscope")
        let releaseURL = cliPackage.appendingPathComponent(".build/release/acidscope")
        let fm = FileManager.default

        let existing = [debugURL, releaseURL].filter { fm.isExecutableFile(atPath: $0.path) }
        if let newest = existing.max(by: { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate < rDate
        }) {
            return newest
        }

        let buildProcess = Process()
        buildProcess.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        buildProcess.arguments = ["swift", "build", "--package-path", cliPackage.path, "--product", "acidscope"]
        buildProcess.environment = ProcessInfo.processInfo.environment
        let errPipe = Pipe()
        buildProcess.standardError = errPipe
        try buildProcess.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        buildProcess.waitUntilExit()
        guard buildProcess.terminationStatus == 0, fm.isExecutableFile(atPath: debugURL.path) else {
            let detail = String(decoding: errData, as: UTF8.self)
            throw NSError(
                domain: "CLIProcessEndToEndTests",
                code: Int(buildProcess.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "Failed to build acidscope CLI on demand: \(detail)"]
            )
        }
        return debugURL
    }

    private struct ProcessResult {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    private func runCLI(
        _ binary: URL,
        args: [String],
        env: [String: String]
    ) async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = binary
                process.arguments = args
                var processEnv = ProcessInfo.processInfo.environment
                for (k, v) in env {
                    processEnv[k] = v
                }
                process.environment = processEnv

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    continuation.resume(returning: ProcessResult(
                        status: process.terminationStatus,
                        stdout: String(decoding: outData, as: UTF8.self),
                        stderr: String(decoding: errData, as: UTF8.self)
                    ))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @Test func cliDrivesLiveControlAPIServerEndToEnd() async throws {
        let binary = try Self.findOrBuildCLIBinary()

        let suiteName = "com.acidscope.tests.cli-e2e.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw NSError(domain: "Test", code: 1)
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-cli-live-\(UUID().uuidString)", isDirectory: true)
        let presetsDir = tempDir.appendingPathComponent("Presets", isDirectory: true)
        let configHome = tempDir.appendingPathComponent("xdg-config", isDirectory: true)
        let acidConfigDir = configHome.appendingPathComponent("acidscope", isDirectory: true)
        try FileManager.default.createDirectory(at: presetsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: acidConfigDir, withIntermediateDirectories: true)

        let storeURL = tempDir.appendingPathComponent("preset-library.json")
        let authURL = tempDir.appendingPathComponent("paired-clients.json")
        let tokenURL = acidConfigDir.appendingPathComponent("local.token")
        let appGroupDir = tempDir.appendingPathComponent("appgroup", isDirectory: true)

        let milk = "author=AcidScope\nfps=60\n[preset00]\n"
        try milk.write(to: presetsDir.appendingPathComponent("Neon - Alpha Wave.milk"), atomically: true, encoding: .utf8)
        try milk.write(to: presetsDir.appendingPathComponent("Retro - Beta Tunnel.milk"), atomically: true, encoding: .utf8)

        let tokenStore = FileLocalAuthTokenStore(localTokenURL: tokenURL, appGroupDirectory: appGroupDir)
        let controller = AcidScopeAppController(
            userDefaults: defaults,
            presetStoreURL: storeURL,
            autoStartControlServer: false,
            authStorageURL: authURL,
            tokenStore: tokenStore
        )

        var rcSettings = controller.remoteControlSettings
        rcSettings.enabled = true
        rcSettings.localhostOnly = true
        rcSettings.bonjourEnabled = false
        rcSettings.port = 8765
        rcSettings.serverName = "Live CLI Test Mac"
        controller.updateRemoteControlSettings(rcSettings, restartIfNeeded: false)

        _ = try await controller.presetManager.addUserFolder(presetsDir)
        controller.rescanPresets()
        let firstPreset = try #require(controller.presets.first)
        controller.addTag("synth", to: firstPreset.id)
        let playlist = try #require(controller.createPlaylist(name: "Live Set", presetIds: [firstPreset.id]))

        guard let boundPort = await controller.startControlServerAsync(overridePort: 0) else {
            throw NSError(domain: "Test", code: 2)
        }
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let baseURL = "http://127.0.0.1:\(boundPort)"
        let env = ["XDG_CONFIG_HOME": configHome.path]
        let decoder = AcidScopeJSONCodec.makeDecoder()

        do {
            // 1. status --json using auto-loaded local.token
            let statusRes = try await runCLI(binary, args: ["status", "--host", baseURL, "--json"], env: env)
            #expect(statusRes.status == 0, "stderr: \(statusRes.stderr)")
            let status = try decoder.decode(AppStateSnapshot.self, from: Data(statusRes.stdout.utf8))
            #expect(status.serverName == "Live CLI Test Mac")
            #expect(status.presetCount == 2)

            // 2. pair via PIN -> saves profile -> authenticate with --profile
            let session = await controller.authManager.startPairingSession()
            let pairRes = try await runCLI(
                binary,
                args: ["pair", "--host", baseURL, "--pin", session.pin, "--profile", "live-test", "--name", "Live E2E CLI", "--json"],
                env: env
            )
            #expect(pairRes.status == 0, "stderr: \(pairRes.stderr)")

            let profStatus = try await runCLI(binary, args: ["status", "--profile", "live-test", "--json"], env: env)
            #expect(profStatus.status == 0, "stderr: \(profStatus.stderr)")

            // 3. preset list / select / next --hard / prev / random
            let listRes = try await runCLI(binary, args: ["preset", "list", "--profile", "live-test", "--json"], env: env)
            #expect(listRes.status == 0, "stderr: \(listRes.stderr)")
            let presetList = try decoder.decode(PresetListResponse.self, from: Data(listRes.stdout.utf8))
            #expect(presetList.totalCount == 2)

            let selRes = try await runCLI(binary, args: ["preset", "select", firstPreset.slug, "--profile", "live-test", "--json"], env: env)
            #expect(selRes.status == 0, "stderr: \(selRes.stderr)")
            let nextRes = try await runCLI(binary, args: ["preset", "next", "--hard", "--profile", "live-test", "--json"], env: env)
            #expect(nextRes.status == 0, "stderr: \(nextRes.stderr)")
            let prevRes = try await runCLI(binary, args: ["preset", "prev", "--profile", "live-test", "--json"], env: env)
            #expect(prevRes.status == 0, "stderr: \(prevRes.stderr)")
            let randRes = try await runCLI(binary, args: ["preset", "random", "--profile", "live-test", "--json"], env: env)
            #expect(randRes.status == 0, "stderr: \(randRes.stderr)")

            // 4. playlist list / use / clear & tag list
            let plListRes = try await runCLI(binary, args: ["playlist", "list", "--profile", "live-test", "--json"], env: env)
            #expect(plListRes.status == 0, "stderr: \(plListRes.stderr)")
            let plUseRes = try await runCLI(binary, args: ["playlist", "use", playlist.slug, "--profile", "live-test", "--json"], env: env)
            #expect(plUseRes.status == 0, "stderr: \(plUseRes.stderr)")
            let plClearRes = try await runCLI(binary, args: ["playlist", "clear", "--profile", "live-test", "--json"], env: env)
            #expect(plClearRes.status == 0, "stderr: \(plClearRes.stderr)")
            let tagRes = try await runCLI(binary, args: ["tag", "list", "--profile", "live-test", "--json"], env: env)
            #expect(tagRes.status == 0, "stderr: \(tagRes.stderr)")

            // 5. playback controls & audio mute/unmute
            for args in [
                ["playback", "pause", "--profile", "live-test"],
                ["playback", "resume", "--profile", "live-test"],
                ["playback", "lock", "--profile", "live-test"],
                ["playback", "unlock", "--profile", "live-test"],
                ["playback", "shuffle", "on", "--profile", "live-test"],
                ["playback", "duration", "45", "--profile", "live-test"],
                ["playback", "beat", "1.5", "--profile", "live-test"],
                ["audio", "mute", "--profile", "live-test"],
                ["audio", "unmute", "--profile", "live-test"]
            ] {
                let res = try await runCLI(binary, args: args, env: env)
                #expect(res.status == 0, "command \(args) failed: \(res.stderr)")
            }

            // 6. visualizer start/stop (local & NDI)
            let startLocal = try await runCLI(binary, args: ["visualizer", "start", "--local", "--profile", "live-test", "--json"], env: env)
            #expect(startLocal.status == 0, "stderr: \(startLocal.stderr)")
            let stopAll = try await runCLI(binary, args: ["visualizer", "stop", "--profile", "live-test", "--json"], env: env)
            #expect(stopAll.status == 0, "stderr: \(stopAll.stderr)")

            // 7. watch --levels --json --count 2 (real WebSocket connection + server event push)
            let watchTask = Task {
                try await runCLI(binary, args: ["watch", "--levels", "--json", "--count", "2", "--profile", "live-test"], env: env)
            }
            try? await Task.sleep(for: .milliseconds(300))
            _ = try? await runCLI(binary, args: ["playback", "lock", "--profile", "live-test"], env: env)
            let watchRes = try await watchTask.value
            #expect(watchRes.status == 0, "watch stderr: \(watchRes.stderr)")
            let watchLines = watchRes.stdout.split(separator: "\n")
            #expect(watchLines.count == 2)

            // 8. snapshot exports valid JPEG from rendered ProjectM frame
            if let pool = controller.surfacePool {
                let engine = try ProjectMOffscreenEngine(width: 320, height: 180)
                pool.updateSurfaces(from: engine)
                let slot = try engine.renderNextSlot()
                pool.publish(slot: slot)

                let outFile = tempDir.appendingPathComponent("live-preview.jpg")
                let snapRes = try await runCLI(
                    binary,
                    args: ["snapshot", "--width", "240", "-o", outFile.path, "--profile", "live-test", "--json"],
                    env: env
                )
                #expect(snapRes.status == 0, "snapshot stderr: \(snapRes.stderr)")
                let jpeg = try Data(contentsOf: outFile)
                #expect(jpeg.count > 16)
                #expect(jpeg[0] == 0xFF && jpeg[1] == 0xD8 && jpeg[2] == 0xFF)
            }

            await controller.stopControlServerAsync()
        } catch {
            await controller.stopControlServerAsync()
            throw error
        }
    }
}
