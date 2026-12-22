import CoreAudio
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

    @Test func writeAudioBufferListHandlesMultiStreamInterleavedPlanarAndSingleInterleaved() {
        let frames = 2
        let sizeOfABL = AudioBufferList.sizeInBytes(maximumBuffers: 2)

        // (a) Multi-stream interleaved: two 2-channel stereo buffers (4 total channels)
        var stream0: [Float] = [0.1, -0.1, 0.2, -0.2] // ch0, ch1
        var stream1: [Float] = [0.3, -0.3, 0.4, -0.4] // ch2, ch3
        let rawMulti = UnsafeMutableRawPointer.allocate(byteCount: sizeOfABL, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawMulti.deallocate() }
        let ablMulti = rawMulti.assumingMemoryBound(to: AudioBufferList.self)
        ablMulti.pointee.mNumberBuffers = 2
        stream0.withUnsafeMutableBufferPointer { s0 in
            stream1.withUnsafeMutableBufferPointer { s1 in
                let ptrs = UnsafeMutableAudioBufferListPointer(ablMulti)
                ptrs[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(s0.count * MemoryLayout<Float>.size), mData: s0.baseAddress)
                ptrs[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(s1.count * MemoryLayout<Float>.size), mData: s1.baseAddress)

                // offset 0 -> stream0 ch0, ch1
                let ring0 = LockFreeAudioRingBuffer(capacityFrames: 64)
                let peak0 = ring0.writeAudioBufferList(ablMulti, frameCount: frames, channelOffset: 0)
                var out0 = [Float](repeating: 0, count: frames * 2)
                let n0 = out0.withUnsafeMutableBufferPointer { ring0.readInterleavedStereo(into: $0.baseAddress!, maxFrames: frames) }
                #expect(n0 == frames)
                #expect(out0 == [0.1, -0.1, 0.2, -0.2])
                #expect(abs(peak0 - 0.2) < 1e-6)

                // offset 2 -> stream1 ch2, ch3
                let ring2 = LockFreeAudioRingBuffer(capacityFrames: 64)
                let peak2 = ring2.writeAudioBufferList(ablMulti, frameCount: frames, channelOffset: 2)
                var out2 = [Float](repeating: 0, count: frames * 2)
                let n2 = out2.withUnsafeMutableBufferPointer { ring2.readInterleavedStereo(into: $0.baseAddress!, maxFrames: frames) }
                #expect(n2 == frames)
                #expect(out2 == [0.3, -0.3, 0.4, -0.4])
                #expect(abs(peak2 - 0.4) < 1e-6)

                // cross-buffer offset 1 -> stream0 ch1, stream1 ch2
                let ring1 = LockFreeAudioRingBuffer(capacityFrames: 64)
                let peak1 = ring1.writeAudioBufferList(ablMulti, frameCount: frames, channelOffset: 1)
                var out1 = [Float](repeating: 0, count: frames * 2)
                let n1 = out1.withUnsafeMutableBufferPointer { ring1.readInterleavedStereo(into: $0.baseAddress!, maxFrames: frames) }
                #expect(n1 == frames)
                #expect(out1 == [-0.1, 0.3, -0.2, 0.4])
                #expect(abs(peak1 - 0.4) < 1e-6)
            }
        }

        // (b) 4-channel pure planar (4 buffers × 1 channel) at offset 2
        var p0: [Float] = [0.05, 0.06]
        var p1: [Float] = [-0.05, -0.06]
        var p2: [Float] = [0.5, 0.6]
        var p3: [Float] = [-0.5, -0.6]
        let rawPlanar = UnsafeMutableRawPointer.allocate(
            byteCount: AudioBufferList.sizeInBytes(maximumBuffers: 4),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPlanar.deallocate() }
        let ablPlanar = rawPlanar.assumingMemoryBound(to: AudioBufferList.self)
        ablPlanar.pointee.mNumberBuffers = 4
        p0.withUnsafeMutableBufferPointer { b0 in
            p1.withUnsafeMutableBufferPointer { b1 in
                p2.withUnsafeMutableBufferPointer { b2 in
                    p3.withUnsafeMutableBufferPointer { b3 in
                        let ptrs = UnsafeMutableAudioBufferListPointer(ablPlanar)
                        ptrs[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(b0.count * MemoryLayout<Float>.size), mData: b0.baseAddress)
                        ptrs[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(b1.count * MemoryLayout<Float>.size), mData: b1.baseAddress)
                        ptrs[2] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(b2.count * MemoryLayout<Float>.size), mData: b2.baseAddress)
                        ptrs[3] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(b3.count * MemoryLayout<Float>.size), mData: b3.baseAddress)

                        let ringP = LockFreeAudioRingBuffer(capacityFrames: 64)
                        let peakP = ringP.writeAudioBufferList(ablPlanar, frameCount: frames, channelOffset: 2)
                        var outP = [Float](repeating: 0, count: frames * 2)
                        let nP = outP.withUnsafeMutableBufferPointer { ringP.readInterleavedStereo(into: $0.baseAddress!, maxFrames: frames) }
                        #expect(nP == frames)
                        #expect(outP == [0.5, -0.5, 0.6, -0.6])
                        #expect(abs(peakP - 0.6) < 1e-6)
                    }
                }
            }
        }

        // (c) Single 4-channel interleaved buffer at offset 2
        var quad: [Float] = [0.01, -0.01, 0.7, -0.7, 0.02, -0.02, 0.8, -0.8]
        let rawSingle = UnsafeMutableRawPointer.allocate(
            byteCount: AudioBufferList.sizeInBytes(maximumBuffers: 1),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawSingle.deallocate() }
        let ablSingle = rawSingle.assumingMemoryBound(to: AudioBufferList.self)
        ablSingle.pointee.mNumberBuffers = 1
        quad.withUnsafeMutableBufferPointer { qb in
            let ptrs = UnsafeMutableAudioBufferListPointer(ablSingle)
            ptrs[0] = AudioBuffer(mNumberChannels: 4, mDataByteSize: UInt32(qb.count * MemoryLayout<Float>.size), mData: qb.baseAddress)

            let ringS = LockFreeAudioRingBuffer(capacityFrames: 64)
            let peakS = ringS.writeAudioBufferList(ablSingle, frameCount: frames, channelOffset: 2)
            var outS = [Float](repeating: 0, count: frames * 2)
            let nS = outS.withUnsafeMutableBufferPointer { ringS.readInterleavedStereo(into: $0.baseAddress!, maxFrames: frames) }
            #expect(nS == frames)
            #expect(outS == [0.7, -0.7, 0.8, -0.8])
            #expect(abs(peakS - 0.8) < 1e-6)
        }
    }
}
