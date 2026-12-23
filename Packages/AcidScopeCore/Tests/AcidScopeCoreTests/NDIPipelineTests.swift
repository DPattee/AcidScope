import AcidScopeAudio
import AcidScopeProtocol
import CNDIBridge
import Foundation
import Metal
import Synchronization
import Testing
@testable import AcidScopeRender

struct NDIPipelineTests {
    @Test func localLoopbackDiscoveryAudioReceiveAndReceiverCount() async throws {
        guard let pool = IOSurfacePool(),
              let sink = NDIVideoSendSink(surfacePool: pool) else {
            Issue.record("Metal device unavailable")
            return
        }

        let streamName = "AcidScope-Test-\(UUID().uuidString.prefix(8))"
        let ring = LockFreeAudioRingBuffer(capacityFrames: 16_384)
        let discovery = NDIDiscoveryService()
        let receiver = NDIAudioReceiveSource(ringBuffer: ring)

        let connected = Atomic<Bool>(false)
        let rxFormat = Mutex<(Double, Int)?>(nil)
        receiver.onConnectionStateChanged = { state in
            if state == .connected {
                connected.store(true, ordering: .releasing)
            }
        }
        receiver.onFormatChanged = { sr, ch in
            rxFormat.withLock { $0 = (sr, ch) }
        }

        // Start sender with audio passthrough enabled and pauseWhenNoReceivers disabled.
        let cfg = NDIVideoState(
            enabled: true,
            streamName: streamName,
            groups: nil,
            width: 320,
            height: 180,
            fps: 30.0,
            pixelFormat: .uyvy,
            includeAudio: true,
            hudBurnIn: false,
            pauseWhenNoReceivers: false,
            receiverCount: 0
        )
        sink.updateConfiguration(cfg)
        sink.waitUntilIdle()
        discovery.start()

        defer {
            receiver.stop()
            discovery.stop()
            sink.stop()
        }

        // Wait up to 5s for loopback discovery to find our sender.
        var foundSource: NDISourceDescriptor?
        for _ in 0..<50 {
            if let match = discovery.discoveredSources.first(where: { $0.name.contains(streamName) }) {
                foundSource = match
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        guard let source = foundSource else {
            Issue.record("NDIDiscoveryService failed to discover loopback stream '\(streamName)' within 5s (found: \(discovery.discoveredSources.map(\.name)))")
            return
        }

        try receiver.start(sourceName: source.name, urlAddress: source.urlAddress, channelOffset: 0)

        // Generate 440 Hz stereo sine chunks at 48 kHz and send over NDI while polling for receipt.
        let sampleRate = 48_000.0
        let framesPerChunk = 1_024
        var pcm = [Float](repeating: 0, count: framesPerChunk * 2)
        var phase: Double = 0
        let phaseInc = 2.0 * .pi * 440.0 / sampleRate
        var totalFramesRead = 0
        var peakObserved: Float = 0
        var readScratch = [Float](repeating: 0, count: 2_048 * 2)
        var sawSenderRX = false

        for _ in 0..<80 {
            for i in 0..<framesPerChunk {
                let s = Float(sin(phase)) * 0.5
                pcm[i * 2] = s
                pcm[i * 2 + 1] = s
                phase += phaseInc
            }
            pcm.withUnsafeBufferPointer { ptr in
                sink.submitProcessedAudio(interleavedStereo: ptr.baseAddress!, frameCount: framesPerChunk, sampleRate: sampleRate)
            }
            try await Task.sleep(for: .milliseconds(50))

            if sink.receiverCount >= 1 {
                sawSenderRX = true
            }
            let n = readScratch.withUnsafeMutableBufferPointer { buf in
                ring.readInterleavedStereo(into: buf.baseAddress!, maxFrames: 2_048)
            }
            if n > 0 {
                totalFramesRead += n
                for i in 0..<(n * 2) {
                    let a = abs(readScratch[i])
                    if a > peakObserved { peakObserved = a }
                }
            }
            if connected.load(ordering: .acquiring) && sawSenderRX && totalFramesRead >= 1_024 && peakObserved > 0.1 {
                break
            }
        }

        let didConnect = connected.load(ordering: .acquiring)
        #expect(didConnect, "Expected NDIAudioReceiveSource to reach .connected")
        #expect(sawSenderRX, "Expected NDIVideoSendSink to report receiverCount >= 1")
        let fmt = rxFormat.withLock { $0 }
        #expect(fmt?.0 == 48_000.0)
        #expect(fmt?.1 == 2)
        #expect(totalFramesRead >= 1_024, "Expected stereo PCM frames received from loopback sender")
        #expect(peakObserved > 0.1, "Expected non-zero 440 Hz audio amplitude (peak=\(peakObserved))")
    }

    @Test func headlessDispatchSourceTimerPacerAndIdlePause() async throws {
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
            height: 144,
            targetFPS: 60
        )

        let publishedCount = Atomic<Int>(0)
        coordinator.onFramePublished = {
            publishedCount.wrappingAdd(1, ordering: .relaxed)
        }

        try coordinator.start()
        defer { coordinator.stop() }

        coordinator.setDisplaySyncActive(false)
        coordinator.setIdle(false)
        try await Task.sleep(for: .milliseconds(500))

        let countActive = publishedCount.load(ordering: .relaxed)
        #expect(countActive >= 12, "Expected steady headless DispatchSourceTimer rendering (frames in 0.5s: \(countActive))")

        coordinator.setIdle(true)
        try await Task.sleep(for: .milliseconds(100))
        let countIdleStart = publishedCount.load(ordering: .relaxed)
        try await Task.sleep(for: .milliseconds(250))
        let countIdleEnd = publishedCount.load(ordering: .relaxed)
        #expect(countIdleEnd == countIdleStart, "Expected 0 rendered frames while idle")
    }

    @Test func resolutionResolverUsesHeadlessNDISizeWhenVisualizerClosed() {
        let resolved = RenderResolutionResolver.resolve(
            preset: .auto,
            isVisualizerOpen: false,
            drawableSize: CGSize(width: 800, height: 600),
            nativeDisplaySize: nil,
            headlessNDISize: (1920, 1080)
        )
        #expect(resolved == (1920, 1080))

        let fallback = RenderResolutionResolver.resolve(
            preset: .auto,
            isVisualizerOpen: false,
            drawableSize: CGSize(width: 800, height: 600),
            nativeDisplaySize: nil,
            headlessNDISize: nil
        )
        #expect(fallback == (1280, 720))

        let oddNDI = RenderResolutionResolver.resolve(
            preset: .auto,
            isVisualizerOpen: false,
            drawableSize: .zero,
            nativeDisplaySize: nil,
            headlessNDISize: (1921, 1081)
        )
        #expect(oddNDI == (1920, 1080))
    }

    @Test func ndiBandwidthEstimateAndFPSFraction() {
        let uyvy1080 = NDIVideoState(width: 1920, height: 1080, fps: 60.0, pixelFormat: .uyvy)
        let bgra1080 = NDIVideoState(width: 1920, height: 1080, fps: 60.0, pixelFormat: .bgra)
        #expect(abs(NDIVideoSendSink.estimatedBandwidthMbps(for: uyvy1080) - 125.0) < 0.5)
        #expect(abs(NDIVideoSendSink.estimatedBandwidthMbps(for: bgra1080) - 250.0) < 0.5)

        let ntsc60 = NDIVideoSendSink.fpsFraction(for: 59.94)
        #expect(ntsc60.num == 60_000 && ntsc60.den == 1_001)
        let exact60 = NDIVideoSendSink.fpsFraction(for: 60.0)
        #expect(exact60.num == 60_000 && exact60.den == 1_000)
    }

    @Test func localLoopbackVideoSendHotReconfigAndPauseWake() async throws {
        guard let pool = IOSurfacePool(),
              let sink = NDIVideoSendSink(surfacePool: pool) else {
            Issue.record("Metal device unavailable")
            return
        }

        let engine = try ProjectMOffscreenEngine(width: 320, height: 180)
        for _ in 0..<4 {
            try engine.render(intoSlot: 0)
        }
        pool.updateSurfaces(from: engine, initialPublishedSlot: 0)

        let streamName = "AcidScope-VidTest-\(UUID().uuidString.prefix(8))"
        let discovery = NDIDiscoveryService()

        let initialConfig = NDIVideoState(
            enabled: true,
            streamName: streamName,
            groups: nil,
            width: 320,
            height: 180,
            fps: 30.0,
            pixelFormat: .uyvy,
            includeAudio: false,
            hudBurnIn: false,
            pauseWhenNoReceivers: true,
            receiverCount: 0
        )
        sink.updateConfiguration(initialConfig)
        sink.waitUntilIdle()
        discovery.start()

        var videoReceiver: acidscope_ndi_receiver_t?
        defer {
            if let videoReceiver {
                acidscope_ndi_receiver_destroy(videoReceiver)
            }
            discovery.stop()
            sink.stop()
        }

        var foundSource: NDISourceDescriptor?
        for _ in 0..<50 {
            if let match = discovery.discoveredSources.first(where: { $0.name.contains(streamName) }) {
                foundSource = match
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let source = foundSource else {
            Issue.record("NDIDiscoveryService failed to discover video loopback stream '\(streamName)' within 5s")
            return
        }

        videoReceiver = source.name.withCString { namePtr in
            if let url = source.urlAddress, !url.isEmpty {
                return url.withCString { urlPtr in
                    acidscope_ndi_receiver_create_video(namePtr, urlPtr, "AcidScope-VidTest-RX", true)
                }
            }
            return acidscope_ndi_receiver_create_video(namePtr, nil, "AcidScope-VidTest-RX", true)
        }
        guard let rx = videoReceiver else {
            Issue.record("Failed to create NDI video test receiver")
            return
        }

        // Wait for sender to wake from standby (`receiverCount >= 1`) and receive a 320x180 frame.
        var got320x180 = false
        var sawWake = false
        var nonZeroBytes320 = false
        var frame = acidscope_ndi_video_frame_t()
        for _ in 0..<60 {
            if sink.receiverCount >= 1 {
                sawWake = true
                sink.submitLatestFrame()
            }
            let status = acidscope_ndi_receiver_capture_video(rx, 80, &frame)
            if status == ACIDSCOPE_NDI_CAPTURE_VIDEO {
                if frame.width == 320 && frame.height == 180 {
                    got320x180 = true
                    if let data = frame.data {
                        let byteCount = min(Int(frame.height) * Int(frame.line_stride_bytes), 4_096)
                        for i in 0..<byteCount where data[i] != 0 {
                            nonZeroBytes320 = true
                            break
                        }
                    }
                }
                acidscope_ndi_receiver_free_video(rx)
                if got320x180 && sawWake && nonZeroBytes320 { break }
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        #expect(sawWake, "Expected pauseWhenNoReceivers sender to wake with receiverCount >= 1")
        #expect(got320x180, "Expected 320x180 video frame from loopback sender")
        #expect(nonZeroBytes320, "Expected non-zero pixel data in 320x180 frame")

        // Hot-reconfigure to 640x360 BGRA while receiver stays connected.
        let hotConfig = NDIVideoState(
            enabled: true,
            streamName: streamName,
            groups: nil,
            width: 640,
            height: 360,
            fps: 30.0,
            pixelFormat: .bgra,
            includeAudio: false,
            hudBurnIn: false,
            pauseWhenNoReceivers: true,
            receiverCount: sink.receiverCount
        )
        sink.updateConfiguration(hotConfig)
        sink.waitUntilIdle()

        var got640x360 = false
        for _ in 0..<60 {
            sink.submitLatestFrame()
            let status = acidscope_ndi_receiver_capture_video(rx, 80, &frame)
            if status == ACIDSCOPE_NDI_CAPTURE_VIDEO {
                if frame.width == 640 && frame.height == 360 {
                    got640x360 = true
                }
                acidscope_ndi_receiver_free_video(rx)
                if got640x360 { break }
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        #expect(got640x360, "Expected hot-reconfigured 640x360 BGRA frame on connected receiver")
    }

    @Test func renderCoordinatorDeliversCleanPreAGCAudioToNDIAndSilenceWhenMuted() async throws {
        guard let pool = IOSurfacePool() else {
            Issue.record("Metal device unavailable")
            return
        }
        let ring = LockFreeAudioRingBuffer(capacityFrames: 16_384)
        let router = AudioRouter(initialSettings: AudioSettings(gainDb: 12.0, agcEnabled: true, isMuted: false))
        let coordinator = RenderCoordinator(
            surfacePool: pool,
            ringBuffer: ring,
            audioRouter: router,
            width: 320,
            height: 180,
            targetFPS: 60
        )

        struct ObservedPCM: Sendable {
            var unmutedFrames = 0
            var unmutedPeak: Float = 0
            var mutedFrames = 0
            var mutedPeak: Float = 0
            var checkMuted = false
        }
        let observed = Mutex<ObservedPCM>(ObservedPCM())
        coordinator.onProcessedPCM = { ptr, frames, _ in
            var peak: Float = 0
            for i in 0..<(frames * 2) {
                let v = abs(ptr[i])
                if v > peak { peak = v }
            }
            observed.withLock { state in
                if state.checkMuted {
                    state.mutedFrames += frames
                    if peak > state.mutedPeak { state.mutedPeak = peak }
                } else {
                    state.unmutedFrames += frames
                    if peak > state.unmutedPeak { state.unmutedPeak = peak }
                }
            }
        }

        try coordinator.start()
        defer { coordinator.stop() }

        let frames = 1_024
        var sine = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let s = Float(sin(2.0 * Double.pi * 440.0 * Double(i) / 48_000.0)) * 0.05
            sine[i * 2] = s
            sine[i * 2 + 1] = s
        }
        for _ in 0..<4 {
            sine.withUnsafeBufferPointer { ptr in
                ring.writeInterleavedStereo(ptr.baseAddress!, frameCount: frames)
            }
        }

        for _ in 0..<40 {
            if observed.withLock({ $0.unmutedFrames }) >= frames * 4 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let unmuted = observed.withLock { $0 }
        #expect(unmuted.unmutedFrames >= frames, "Expected pre-AGC audio delivered to onProcessedPCM")
        #expect(unmuted.unmutedPeak > 0.04 && unmuted.unmutedPeak < 0.06, "Expected clean pre-AGC amplitude ~0.05, got \(unmuted.unmutedPeak)")

        // Now mute and verify onProcessedPCM receives zeros.
        router.settings = AudioSettings(gainDb: 12.0, agcEnabled: true, isMuted: true)
        observed.withLock { $0.checkMuted = true }
        for _ in 0..<3 {
            sine.withUnsafeBufferPointer { ptr in
                ring.writeInterleavedStereo(ptr.baseAddress!, frameCount: frames)
            }
        }
        for _ in 0..<40 {
            if observed.withLock({ $0.mutedFrames }) >= frames * 3 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let muted = observed.withLock { $0 }
        #expect(muted.mutedFrames >= frames, "Expected muted chunks delivered to onProcessedPCM")
        #expect(muted.mutedPeak == 0.0, "Expected silence when muted, got peak \(muted.mutedPeak)")
    }

    @Test func initialFrameLatchWaitsUntilTextureIsPublishedInPauseWhenNoReceiversMode() async throws {
        guard let pool = IOSurfacePool(),
              let sink = NDIVideoSendSink(surfacePool: pool) else {
            Issue.record("Metal device unavailable")
            return
        }

        let cfg = NDIVideoState(
            enabled: true,
            streamName: "AcidScope-LatchTest-\(UUID().uuidString.prefix(8))",
            groups: nil,
            width: 320,
            height: 180,
            fps: 30.0,
            pixelFormat: .uyvy,
            includeAudio: false,
            hudBurnIn: false,
            pauseWhenNoReceivers: true,
            receiverCount: 0
        )
        sink.updateConfiguration(cfg)
        sink.waitUntilIdle()
        defer { sink.stop() }

        #expect(sink.hasSentInitialFrame == false, "Expected sentInitialFrame to stay false before any texture is published")

        let engine = try ProjectMOffscreenEngine(width: 320, height: 180)
        try engine.render(intoSlot: 0)
        pool.updateSurfaces(from: engine, initialPublishedSlot: 0)

        sink.submitLatestFrame()
        for _ in 0..<40 {
            if sink.hasSentInitialFrame { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        sink.waitUntilIdle()

        #expect(sink.hasSentInitialFrame == true, "Expected sentInitialFrame to become true once a published texture is sent")
    }
}
