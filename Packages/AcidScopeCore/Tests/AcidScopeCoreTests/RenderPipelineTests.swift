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

    @Test func slotLeasePreventsOverwriteWhileReaderInFlight() throws {
        guard let pool = IOSurfacePool() else {
            Issue.record("No Metal device available")
            return
        }

        let engine = try ProjectMOffscreenEngine(width: 128, height: 128)
        #expect(ProjectMOffscreenEngine.poolSize == 4)

        try engine.render(intoSlot: 0)
        pool.updateSurfaces(from: engine, initialPublishedSlot: 0)

        guard let lease0 = pool.acquireLatestTexture() else {
            Issue.record("Expected initial published lease on slot 0")
            return
        }
        #expect(lease0.slot == 0)

        guard let w1 = pool.claimWritableSlot(timeoutSeconds: 0.05) else {
            Issue.record("Expected free writable slot while slot 0 is latest+leased")
            return
        }
        #expect(w1 != 0)
        try engine.render(intoSlot: w1)
        pool.publish(slot: w1)

        guard let lease1 = pool.acquireLatestTexture() else {
            Issue.record("Expected lease on slot \(w1)")
            return
        }
        #expect(lease1.slot == w1)

        guard let w2 = pool.claimWritableSlot(timeoutSeconds: 0.05) else {
            Issue.record("Expected free writable slot 2")
            return
        }
        #expect(w2 != 0 && w2 != w1)
        try engine.render(intoSlot: w2)
        pool.publish(slot: w2)

        guard let lease2 = pool.acquireLatestTexture() else {
            Issue.record("Expected lease on slot \(w2)")
            return
        }
        #expect(lease2.slot == w2)

        guard let w3 = pool.claimWritableSlot(timeoutSeconds: 0.05) else {
            Issue.record("Expected free writable slot 3")
            return
        }
        #expect(w3 != 0 && w3 != w1 && w3 != w2)
        try engine.render(intoSlot: w3)
        pool.publish(slot: w3)

        // All 4 slots are now occupied: 0, w1, w2 are leased, and w3 is latestSlot.
        #expect(pool.claimWritableSlot(timeoutSeconds: 0.03) == nil)

        // Releasing lease0 frees slot 0 immediately.
        lease0.release()
        // Double release must be idempotent.
        lease0.release()

        guard let reclaimed = pool.claimWritableSlot(timeoutSeconds: 0.05) else {
            Issue.record("Expected released slot 0 to be reclaimed")
            return
        }
        #expect(reclaimed == 0)
        pool.abandonWriteSlot(reclaimed)

        // Atomic zero-flicker resize swap ignores stale-generation lease releases.
        let oldGen = pool.currentGeneration
        try engine.resize(width: 256, height: 144)
        try engine.render(intoSlot: 0)
        pool.updateSurfaces(from: engine, initialPublishedSlot: 0)
        #expect(pool.currentGeneration > oldGen)
        #expect(pool.currentDimensions.width == 256 && pool.currentDimensions.height == 144)

        guard let afterResize = pool.latestTexture() else {
            Issue.record("Expected zero-flicker published frame immediately after resize")
            return
        }
        #expect(afterResize.slot == 0 && afterResize.width == 256 && afterResize.height == 144)

        // Releasing old-generation leases must not corrupt the new generation.
        lease1.release()
        lease2.release()
        guard let postStale = pool.claimWritableSlot(timeoutSeconds: 0.05) else {
            Issue.record("Expected writable slot after stale releases")
            return
        }
        #expect(postStale != 0)
        pool.abandonWriteSlot(postStale)
    }

    @Test func renderResolutionResolverHandles4KAndScaledRetina() {
        let native4K = CGSize(width: 3840, height: 2160)

        let autoNative4K = RenderResolutionResolver.resolve(
            preset: .auto,
            isVisualizerOpen: true,
            drawableSize: native4K,
            nativeDisplaySize: native4K
        )
        #expect(autoNative4K == (3840, 2160))

        // 4K monitor running "Looks like 2560x1440" scaled HiDPI creates a 5120x2880 backing drawable.
        let autoScaled4K = RenderResolutionResolver.resolve(
            preset: .auto,
            isVisualizerOpen: true,
            drawableSize: CGSize(width: 5120, height: 2880),
            nativeDisplaySize: native4K
        )
        #expect(autoScaled4K == (3840, 2160))

        let autoWindowed = RenderResolutionResolver.resolve(
            preset: .auto,
            isVisualizerOpen: true,
            drawableSize: CGSize(width: 1600, height: 900),
            nativeDisplaySize: native4K
        )
        #expect(autoWindowed == (1600, 900))

        let autoPortrait4K = RenderResolutionResolver.resolve(
            preset: .auto,
            isVisualizerOpen: true,
            drawableSize: CGSize(width: 2880, height: 5120),
            nativeDisplaySize: native4K
        )
        #expect(autoPortrait4K == (2160, 3840))

        let autoOdd = RenderResolutionResolver.resolve(
            preset: .auto,
            isVisualizerOpen: true,
            drawableSize: CGSize(width: 1921, height: 1081),
            nativeDisplaySize: native4K
        )
        #expect(autoOdd == (1920, 1080))

        let autoClosed = RenderResolutionResolver.resolve(
            preset: .auto,
            isVisualizerOpen: false,
            drawableSize: native4K,
            nativeDisplaySize: native4K
        )
        #expect(autoClosed == (1280, 720))

        #expect(RenderResolutionResolver.resolve(preset: .fhd1080, isVisualizerOpen: false, drawableSize: native4K, nativeDisplaySize: native4K) == (1920, 1080))
        #expect(RenderResolutionResolver.resolve(preset: .qhd1440, isVisualizerOpen: true, drawableSize: native4K, nativeDisplaySize: native4K) == (2560, 1440))
        #expect(RenderResolutionResolver.resolve(preset: .uhd4k, isVisualizerOpen: true, drawableSize: CGSize(width: 800, height: 600), nativeDisplaySize: nil) == (3840, 2160))
    }

    @Test func displaySyncPaced4KResizeAndRender() async throws {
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
            width: 640,
            height: 360,
            targetFPS: 60
        )

        let errorBox = Mutex<String?>(nil)
        coordinator.onError = { msg in
            errorBox.withLock { $0 = msg }
        }

        try coordinator.start()
        defer { coordinator.stop() }

        coordinator.setDisplaySyncActive(true)
        let presetURL = Self.repoPresetsDir().appendingPathComponent("AcidScope - Neon Oscilloscope.milk")
        coordinator.loadPreset(at: presetURL.path, transition: .hard)
        coordinator.resize(width: 3840, height: 2160)

        var saw4K = false
        for _ in 0..<25 {
            coordinator.notifyDisplayVSync()
            try await Task.sleep(for: .milliseconds(40))
            if let snap = pool.latestTexture(), snap.width == 3840 && snap.height == 2160 {
                saw4K = true
                break
            }
        }

        #expect(errorBox.withLock { $0 } == nil)
        #expect(saw4K, "Expected published IOSurface texture resized cleanly to 3840x2160")
    }

    @Test func idleModeHaltsRenderingAndResumesCleanly() async throws {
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
            width: 256,
            height: 256,
            targetFPS: 60
        )

        let metricsBox = Mutex<RenderMetrics?>(nil)
        coordinator.onMetrics = { m in
            metricsBox.withLock { $0 = m }
        }
        let publishedCount = Atomic<Int>(0)
        coordinator.onFramePublished = {
            publishedCount.wrappingAdd(1, ordering: .relaxed)
        }

        try coordinator.start()
        defer { coordinator.stop() }

        let presetURL = Self.repoPresetsDir().appendingPathComponent("AcidScope - Neon Oscilloscope.milk")
        coordinator.loadPreset(at: presetURL.path, transition: .hard)
        try await Task.sleep(for: .milliseconds(150))

        guard let beforeIdle = pool.latestTexture() else {
            Issue.record("Expected published texture before entering idle mode")
            return
        }

        coordinator.setIdle(true)
        try await Task.sleep(for: .milliseconds(150))
        let idleMetrics = metricsBox.withLock { $0 }
        #expect(idleMetrics?.renderFps == 0)

        let slotAtIdle = pool.latestTexture()?.slot
        let publishedAtIdle = publishedCount.load(ordering: .relaxed)
        try await Task.sleep(for: .milliseconds(150))
        #expect(pool.latestTexture()?.slot == slotAtIdle)
        #expect(publishedCount.load(ordering: .relaxed) == publishedAtIdle)

        // Push stale audio while idle and confirm resuming drains it cleanly
        let stalePCM = [Float](repeating: 0.42, count: 128 * 2)
        stalePCM.withUnsafeBufferPointer {
            ring.writeInterleavedStereo($0.baseAddress!, frameCount: 128)
        }
        #expect(ring.availableFrames == 128)

        // Resume rendering cleanly
        coordinator.setIdle(false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(ring.availableFrames == 0)
        guard let afterResume = pool.latestTexture() else {
            Issue.record("Expected published texture after resuming from idle mode")
            return
        }
        #expect(afterResume.generation >= beforeIdle.generation)
        let publishedAfterResume = publishedCount.load(ordering: .relaxed)
        #expect(publishedAfterResume > publishedAtIdle)
    }
}
