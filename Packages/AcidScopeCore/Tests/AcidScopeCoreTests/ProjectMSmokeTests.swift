import Foundation
import Testing
@testable import AcidScopeRender

struct ProjectMSmokeTests {
    private static func makeStereoTestPCM(frames: Int = 1024, phaseOffset: Double = 0) -> [Float] {
        var samples = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let t = (Double(i) + phaseOffset) / 48_000.0
            let bass = sin(2.0 * .pi * 90.0 * t) * 0.65
            let mid = sin(2.0 * .pi * 440.0 * t) * 0.30
            let treb = sin(2.0 * .pi * 3200.0 * t) * 0.15
            samples[i * 2] = Float(bass + mid + treb)
            samples[i * 2 + 1] = Float(bass - mid * 0.8 + treb)
        }
        return samples
    }

    private static func findRepoPresetsDir() -> URL {
        // Resolve relative to this source file:
        // Tests/AcidScopeCoreTests/ProjectMSmokeTests.swift -> repo root
        let fileURL = URL(fileURLWithPath: #filePath)
        return fileURL
            .deletingLastPathComponent() // AcidScopeCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // AcidScopeCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // AcidScope repo root
            .appendingPathComponent("ThirdParty/Presets", isDirectory: true)
    }

    @Test func offscreenEngineCreatesAndRendersNonEmptyPixels() throws {
        let engine = try ProjectMOffscreenEngine(width: 512, height: 512)
        #expect(engine.ioSurface != nil)
        #expect(!engine.glRenderer.isEmpty)
        #expect(!engine.libraryVersion.isEmpty)

        print("ProjectM version=\(engine.libraryVersion), GL_RENDERER=\(engine.glRenderer)")

        for frame in 0..<5 {
            engine.addPCMStereo(Self.makeStereoTestPCM(frames: 1024, phaseOffset: Double(frame * 1024)))
            try engine.renderFrame()
        }

        let stats = engine.inspectPixels(threshold: 4)
        print("Default idle render: nonBlack=\(stats.nonBlackPixelCount)/\(stats.width * stats.height), maxRGBSum=\(stats.maxRGBSum)")
        #expect(stats.nonBlackPixelCount > 0)
    }

    @Test func allBundledStarterPresetsRenderCleanly() throws {
        let presetsDir = Self.findRepoPresetsDir()
        let contents = try FileManager.default.contentsOfDirectory(
            at: presetsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let milkFiles = contents
            .filter { $0.pathExtension.lowercased() == "milk" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        #expect(milkFiles.count >= 15, "Expected at least 15 bundled .milk presets, found \(milkFiles.count)")

        let engine = try ProjectMOffscreenEngine(width: 512, height: 512)
        engine.setPresetLocked(true)

        final class FailureCollector: @unchecked Sendable {
            private let lock = NSLock()
            var failures: [String] = []
            func record(_ name: String, _ message: String) {
                lock.lock()
                failures.append("\(name): \(message)")
                lock.unlock()
            }
        }
        let collector = FailureCollector()
        engine.setPresetFailedHandler { name, message in
            collector.record(name, message)
        }

        for (idx, presetURL) in milkFiles.enumerated() {
            engine.loadPreset(at: presetURL.path, smoothTransition: false)
            for frame in 0..<4 {
                engine.addPCMStereo(Self.makeStereoTestPCM(frames: 1024, phaseOffset: Double((idx * 4 + frame) * 1024)))
                try engine.renderFrame()
            }
            let stats = engine.inspectPixels(threshold: 4)
            #expect(
                stats.nonBlackPixelCount > 0,
                "Preset \(presetURL.lastPathComponent) produced empty/black output (maxRGBSum=\(stats.maxRGBSum))"
            )
        }

        #expect(collector.failures.isEmpty, "Preset switch failures: \(collector.failures.joined(separator: "; "))")
    }
}
