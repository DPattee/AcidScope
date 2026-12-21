import Foundation
import Testing
@testable import AcidScopeRender

struct NDISmokeTests {
    private static func findStagedNDIDylib() -> URL {
        let fileURL = URL(fileURLWithPath: #filePath)
        return fileURL
            .deletingLastPathComponent() // AcidScopeCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // AcidScopeCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // AcidScope repo root
            .appendingPathComponent("ThirdParty/NDI/libndi.dylib")
    }

    @Test func stagedNDIDylibLoadsAndInitializes() throws {
        let dylibURL = Self.findStagedNDIDylib()
        #expect(FileManager.default.fileExists(atPath: dylibURL.path), "Missing staged libndi.dylib at \(dylibURL.path)")

        try NDIBridge.load(explicitPath: dylibURL.path)
        #expect(NDIBridge.isLoaded)
        #expect(NDIBridge.isSupportedCPU())

        let initialized = NDIBridge.initialize()
        #expect(initialized, "NDIlib_initialize() returned false")
        defer { NDIBridge.destroy() }

        let version = NDIBridge.version()
        print("NDI runtime version=\(version), path=\(NDIBridge.loadedPath)")
        #expect(!version.isEmpty)
        #expect(version.contains("NDI"))
    }
}
