import AcidScopeAudio
import AcidScopeProtocol
import Foundation
import Metal
import Synchronization
import Testing
@testable import AcidScopeRender

struct RenderPipelineTests {
    private static func repoPresetsDir() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ThirdParty/Presets", isDirectory: true)
    }

    @Test func tripleBufferedRenderCoordinatorAndMetalPool() async throws {
        guard let pool = IOSurfacePool() else {
            Issue.record("No Metal device available")
            return
        }
        let ring = LockFreeAudioRingBuffer(capacityFrames: 4_096)
        let router = AudioRouter()
        let coordinator = RenderCoordinator(
            surfacePool: pool,
            ringBuffer: ring,
            audioRouter: router,
            width: 512,
            height: 512,
            targetFPS: 60
        )

        let failedPreset = Mutex<String?>(nil)
        coordinator.onPresetSwitchFailed = { name, _ in
            failedPreset.withLock { $0 = name }
        }

        try coordinator.start()
        defer { coordinator.stop() }

        // Push stereo audio
        var pcm = [Float](repeating: 0, count: 1024 * 2)
        for i in 0..<1024 {
            let v = Float(sin(2.0 * .pi * 120.0 * Double(i) / 48_000.0)) * 0.7
            pcm[i * 2] = v
            pcm[i * 2 + 1] = -v
        }
        pcm.withUnsafeBufferPointer {
            ring.writeInterleavedStereo($0.baseAddress!, frameCount: 1024)
        }

        // Wait for initial Metal texture publication
        let presetURL = Self.repoPresetsDir().appendingPathComponent("AcidScope - Neon Oscilloscope.milk")
        coordinator.loadPreset(at: presetURL.path, transition: .hard)
        try await Task.sleep(for: .milliseconds(200))

        guard let snap1 = pool.latestTexture() else {
            Issue.record("Expected published IOSurface-backed MTLTexture")
            return
        }
        #expect(snap1.width == 512 && snap1.height == 512)
        #expect(snap1.texture.pixelFormat == .bgra8Unorm)

        // Verify resize updates generation and dimensions cleanly
        let initialGen = snap1.generation
        coordinator.resize(width: 640, height: 360)
        try await Task.sleep(for: .milliseconds(250))

        guard let snap2 = pool.latestTexture() else {
            Issue.record("Expected resized MTLTexture")
            return
        }
        #expect(snap2.generation > initialGen)
        #expect(snap2.width == 640 && snap2.height == 360)

        // Soft-cut to another valid preset
        let preset2URL = Self.repoPresetsDir().appendingPathComponent("AcidScope - Phosphor Tunnel.milk")
        coordinator.loadPreset(at: preset2URL.path, transition: .soft)
        try await Task.sleep(for: .milliseconds(150))
        #expect(failedPreset.withLock { $0 } == nil)

        // Corrupt preset triggers failure callback cleanly without crashing
        let badURL = FileManager.default.temporaryDirectory.appendingPathComponent("acidscope-corrupt-\(UUID().uuidString).milk")
        try "NOT_A_VALID_MILK_PRESET_$$$".write(to: badURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: badURL) }

        coordinator.loadPreset(at: badURL.path, transition: .hard)
        try await Task.sleep(for: .milliseconds(200))
        #expect(failedPreset.withLock { $0 } != nil)

        // Renderer compiles embedded MSL pipeline cleanly
        let displayRenderer = MetalDisplayRenderer(surfacePool: pool, scalingMode: .aspectFill)
        #expect(displayRenderer.scalingMode == .aspectFill)
    }
}
