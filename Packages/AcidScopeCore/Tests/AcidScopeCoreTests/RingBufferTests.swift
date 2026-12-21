import Foundation
import Testing
@testable import AcidScopeAudio

struct RingBufferTests {
    @Test func concurrentSPSCStressTestZeroRaces() async {
        let ring = LockFreeAudioRingBuffer(capacityFrames: 4_096)
        let totalFrames = 500_000
        let chunkFrames = 256

        let producerTask = Task.detached(priority: .userInitiated) {
            var buf = [Float](repeating: 0, count: chunkFrames * 2)
            var sent = 0
            while sent < totalFrames {
                let count = min(chunkFrames, totalFrames - sent)
                for i in 0..<count {
                    let v = Float((sent + i) % 1024) / 1024.0
                    buf[i * 2] = v
                    buf[i * 2 + 1] = -v
                }
                buf.withUnsafeBufferPointer { ptr in
                    ring.writeInterleavedStereo(ptr.baseAddress!, frameCount: count)
                }
                sent += count
                if sent % 8192 == 0 {
                    await Task.yield()
                }
            }
            return sent
        }

        let consumerTask = Task.detached(priority: .userInitiated) {
            var out = [Float](repeating: 0, count: chunkFrames * 2)
            var received = 0
            var finiteOK = true
            let deadline = Date().addingTimeInterval(10.0)
            while received < totalFrames && Date() < deadline {
                let n = out.withUnsafeMutableBufferPointer { ptr in
                    ring.readInterleavedStereo(into: ptr.baseAddress!, maxFrames: chunkFrames, maxLatencyFrames: 4_096)
                }
                if n > 0 {
                    for i in 0..<(n * 2) {
                        if !out[i].isFinite || abs(out[i]) > 1.0 {
                            finiteOK = false
                        }
                    }
                    received += n
                } else if producerTask.isCancelled {
                    break
                } else {
                    await Task.yield()
                }
                if Int(ring.droppedFrameCount) + received >= totalFrames {
                    break
                }
            }
            return (received, finiteOK)
        }

        let sent = await producerTask.value
        let (received, finiteOK) = await consumerTask.value
        let dropped = Int(ring.droppedFrameCount)

        #expect(finiteOK)
        #expect(sent == totalFrames)
        #expect(received > 0)
        #expect(received + dropped <= totalFrames + 1)
    }

    @Test func overflowDropsExcessAndLatencyCapSkipsOldest() {
        let ring = LockFreeAudioRingBuffer(capacityFrames: 128)
        let block = [Float](repeating: 0.5, count: 200 * 2)
        block.withUnsafeBufferPointer { ptr in
            ring.writeInterleavedStereo(ptr.baseAddress!, frameCount: 200)
        }
        #expect(ring.availableFrames == 128)
        #expect(ring.droppedFrameCount == 72)

        // Read with latency cap = 32; should skip 96 oldest frames
        var out = [Float](repeating: 0, count: 32 * 2)
        let read = out.withUnsafeMutableBufferPointer { ptr in
            ring.readInterleavedStereo(into: ptr.baseAddress!, maxFrames: 32, maxLatencyFrames: 32)
        }
        #expect(read == 32)
        #expect(ring.availableFrames == 0)
        #expect(ring.droppedFrameCount == 72 + 96)
    }

    @Test func planarAndMonoConversion() {
        let ring = LockFreeAudioRingBuffer(capacityFrames: 256)
        let left: [Float] = [0.25, 0.5, 0.75]
        let right: [Float] = [-0.25, -0.5, -0.75]
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                ring.writePlanarStereo(left: l.baseAddress!, right: r.baseAddress!, frameCount: 3)
            }
        }
        var out = [Float](repeating: 0, count: 6)
        let read = out.withUnsafeMutableBufferPointer { ptr in
            ring.readInterleavedStereo(into: ptr.baseAddress!, maxFrames: 3)
        }
        #expect(read == 3)
        #expect(out == [0.25, -0.25, 0.5, -0.5, 0.75, -0.75])

        let mono: [Float] = [0.4, 0.8]
        mono.withUnsafeBufferPointer { m in
            ring.writeMono(m.baseAddress!, frameCount: 2)
        }
        var monoOut = [Float](repeating: 0, count: 4)
        let readMono = monoOut.withUnsafeMutableBufferPointer { ptr in
            ring.readInterleavedStereo(into: ptr.baseAddress!, maxFrames: 2)
        }
        #expect(readMono == 2)
        #expect(monoOut == [0.4, 0.4, 0.8, 0.8])
    }

    @Test func requestResetDrainsBufferedFramesOnConsumer() {
        let ring = LockFreeAudioRingBuffer(capacityFrames: 128)
        let stale = [Float](repeating: 0.75, count: 16 * 2)
        stale.withUnsafeBufferPointer { ptr in
            ring.writeInterleavedStereo(ptr.baseAddress!, frameCount: 16)
        }
        #expect(ring.availableFrames == 16)

        ring.requestReset()
        var out = [Float](repeating: 0, count: 16 * 2)
        let drained = out.withUnsafeMutableBufferPointer { ptr in
            ring.readInterleavedStereo(into: ptr.baseAddress!, maxFrames: 16)
        }
        #expect(drained == 0)
        #expect(ring.availableFrames == 0)

        let fresh: [Float] = [0.2, -0.2, 0.4, -0.4]
        fresh.withUnsafeBufferPointer { ptr in
            ring.writeInterleavedStereo(ptr.baseAddress!, frameCount: 2)
        }
        var freshOut = [Float](repeating: 0, count: 4)
        let readFresh = freshOut.withUnsafeMutableBufferPointer { ptr in
            ring.readInterleavedStereo(into: ptr.baseAddress!, maxFrames: 2)
        }
        #expect(readFresh == 2)
        #expect(freshOut == fresh)
    }
}
