import AcidScopeAudio
import AcidScopeProtocol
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
}
