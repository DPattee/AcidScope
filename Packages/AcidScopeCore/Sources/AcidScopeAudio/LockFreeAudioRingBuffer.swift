import CoreAudio
import Foundation
import Synchronization

/// Lock-free, allocation-free Single-Producer Single-Consumer (SPSC) ring buffer
/// storing interleaved Float32 stereo PCM frames (`LRLRLR...`).
///
/// Producer-owned (`writeIndex`) and consumer-owned (`readIndex`) atomics are isolated
/// onto separate 128-byte cache lines (Apple Silicon L1/L2 line size) to eliminate false sharing.
///
/// Strict TSan ownership rules:
/// - **Producer** exclusively writes `writeIndex` (`.releasing`) and reads `readIndex` (`.acquiring`).
/// - **Consumer** exclusively writes `readIndex` (`.releasing`) and reads `writeIndex` (`.acquiring`).
public final class LockFreeAudioRingBuffer: @unchecked Sendable {
    private struct CacheLineAlignedAtomicUInt64: ~Copyable {
        let value: Atomic<UInt64>
        // Pad out to 128 bytes so adjacent producer/consumer atomics never share a cache line.
        private let pad0: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        private let pad1: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        private let pad2: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        private let pad3: (UInt64, UInt64, UInt64) = (0, 0, 0)

        init(_ initialValue: UInt64) {
            self.value = Atomic<UInt64>(initialValue)
        }
    }

    public let capacityFrames: Int
    private let mask: UInt64
    private let storage: UnsafeMutableBufferPointer<Float>
    private let producerWrite = CacheLineAlignedAtomicUInt64(0)
    private let consumerRead = CacheLineAlignedAtomicUInt64(0)
    private let droppedFrames = Atomic<UInt64>(0)
    private let pendingReset = Atomic<Bool>(false)

    /// Creates a ring buffer with capacity rounded up to the next power of two (default: 16,384 stereo frames).
    public init(capacityFrames requested: Int = 16_384) {
        precondition(requested >= 2, "Ring buffer capacity must be >= 2 frames")
        var pow2 = 1
        while pow2 < requested {
            pow2 <<= 1
        }
        self.capacityFrames = pow2
        self.mask = UInt64(pow2 - 1)
        let pointer = UnsafeMutablePointer<Float>.allocate(capacity: pow2 * 2)
        pointer.initialize(repeating: 0, count: pow2 * 2)
        self.storage = UnsafeMutableBufferPointer(start: pointer, count: pow2 * 2)
    }

    deinit {
        storage.baseAddress?.deinitialize(count: storage.count)
        storage.baseAddress?.deallocate()
    }

    /// Approximate number of unread stereo frames currently buffered.
    /// Loads `readIndex` before `writeIndex` and guards against monotonic skew to avoid unsigned underflow.
    public var availableFrames: Int {
        let r = consumerRead.value.load(ordering: .acquiring)
        let w = producerWrite.value.load(ordering: .acquiring)
        guard w >= r else { return 0 }
        return Int(min(w &- r, UInt64(capacityFrames)))
    }

    public var droppedFrameCount: UInt64 {
        droppedFrames.load(ordering: .acquiring)
    }

    /// Resets the buffer by advancing `readIndex` to `writeIndex` (consumer-only or while stopped).
    public func reset() {
        let w = producerWrite.value.load(ordering: .acquiring)
        consumerRead.value.store(w, ordering: .releasing)
        droppedFrames.store(0, ordering: .releasing)
    }

    /// Requests that the consumer thread discard all buffered unread frames on its next read.
    /// Safe to call from any thread without violating single-consumer `readIndex` ownership.
    public func requestReset() {
        pendingReset.store(true, ordering: .releasing)
    }

    // MARK: - Producer API (Real-Time Safe, Lock-Free, Allocation-Free)

    @inline(__always)
    private func reserveWriteFrames(_ requestedFrames: Int) -> (writeCursor: UInt64, count: Int) {
        let w = producerWrite.value.load(ordering: .relaxed)
        let r = consumerRead.value.load(ordering: .acquiring)
        let used = w >= r ? (w &- r) : 0
        let cap = UInt64(capacityFrames)
        let free = cap &- min(used, cap)
        let req = UInt64(requestedFrames)
        let toWrite = min(req, free)
        if toWrite < req {
            droppedFrames.wrappingAdd(req &- toWrite, ordering: .relaxed)
        }
        return (w, Int(toWrite))
    }

    @inline(__always)
    public func writeInterleavedStereo(_ samples: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0, let base = storage.baseAddress else { return }
        let (w, count) = reserveWriteFrames(frameCount)
        guard count > 0 else { return }

        let startSlot = Int(w & mask)
        let firstPart = min(count, capacityFrames - startSlot)
        let secondPart = count - firstPart

        (base + startSlot * 2).update(from: samples, count: firstPart * 2)
        if secondPart > 0 {
            base.update(from: samples + firstPart * 2, count: secondPart * 2)
        }
        producerWrite.value.store(w &+ UInt64(count), ordering: .releasing)
    }

    @inline(__always)
    public func writePlanarStereo(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0, let base = storage.baseAddress else { return }
        let (w, count) = reserveWriteFrames(frameCount)
        guard count > 0 else { return }

        let startSlot = Int(w & mask)
        let firstPart = min(count, capacityFrames - startSlot)
        let secondPart = count - firstPart

        var dst = base + startSlot * 2
        for i in 0..<firstPart {
            dst[i * 2] = left[i]
            dst[i * 2 + 1] = right[i]
        }
        if secondPart > 0 {
            dst = base
            let l2 = left + firstPart
            let r2 = right + firstPart
            for i in 0..<secondPart {
                dst[i * 2] = l2[i]
                dst[i * 2 + 1] = r2[i]
            }
        }
        producerWrite.value.store(w &+ UInt64(count), ordering: .releasing)
    }

    @inline(__always)
    public func writeMono(_ samples: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0, let base = storage.baseAddress else { return }
        let (w, count) = reserveWriteFrames(frameCount)
        guard count > 0 else { return }

        let startSlot = Int(w & mask)
        let firstPart = min(count, capacityFrames - startSlot)
        let secondPart = count - firstPart

        var dst = base + startSlot * 2
        for i in 0..<firstPart {
            let s = samples[i]
            dst[i * 2] = s
            dst[i * 2 + 1] = s
        }
        if secondPart > 0 {
            dst = base
            let src2 = samples + firstPart
            for i in 0..<secondPart {
                let s = src2[i]
                dst[i * 2] = s
                dst[i * 2 + 1] = s
            }
        }
        producerWrite.value.store(w &+ UInt64(count), ordering: .releasing)
    }

    /// Writes interleaved or non-interleaved Float32 samples from a Core Audio `AudioBufferList`
    /// with zero allocations, zero locks, and single-pass peak measurement (including when full).
    /// - Returns: The peak absolute sample value observed across all incoming frames.
    @discardableResult
    @inline(__always)
    public func writeAudioBufferList(
        _ bufferList: UnsafePointer<AudioBufferList>,
        frameCount: Int,
        channelOffset: Int = 0
    ) -> Float {
        guard frameCount > 0, let base = storage.baseAddress else { return 0 }
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
        guard abl.count > 0 else { return 0 }

        var maxAbs: Float = 0

        if abl.count == 1 {
            let buf = abl[0]
            guard let mData = buf.mData else { return 0 }
            let channels = Int(buf.mNumberChannels)
            guard channels > 0 else { return 0 }
            let floatPtr = mData.assumingMemoryBound(to: Float.self)
            let maxFramesInBuf = Int(buf.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            let frames = min(frameCount, maxFramesInBuf)
            guard frames > 0 else { return 0 }

            let (w, count) = reserveWriteFrames(frames)

            if channels == 1 {
                if count > 0 {
                    let startSlot = Int(w & mask)
                    let firstPart = min(count, capacityFrames - startSlot)
                    let secondPart = count - firstPart
                    var dst = base + startSlot * 2
                    for i in 0..<firstPart {
                        let s = floatPtr[i]
                        let a = abs(s)
                        if a > maxAbs { maxAbs = a }
                        dst[i * 2] = s
                        dst[i * 2 + 1] = s
                    }
                    if secondPart > 0 {
                        dst = base
                        let src2 = floatPtr + firstPart
                        for i in 0..<secondPart {
                            let s = src2[i]
                            let a = abs(s)
                            if a > maxAbs { maxAbs = a }
                            dst[i * 2] = s
                            dst[i * 2 + 1] = s
                        }
                    }
                    producerWrite.value.store(w &+ UInt64(count), ordering: .releasing)
                }
                if count < frames {
                    for i in count..<frames {
                        let a = abs(floatPtr[i])
                        if a > maxAbs { maxAbs = a }
                    }
                }
            } else if channels == 2 && channelOffset == 0 {
                if count > 0 {
                    let startSlot = Int(w & mask)
                    let firstPart = min(count, capacityFrames - startSlot)
                    let secondPart = count - firstPart
                    (base + startSlot * 2).update(from: floatPtr, count: firstPart * 2)
                    if secondPart > 0 {
                        base.update(from: floatPtr + firstPart * 2, count: secondPart * 2)
                    }
                    producerWrite.value.store(w &+ UInt64(count), ordering: .releasing)
                }
                let sampleCount = frames * 2
                for i in 0..<sampleCount {
                    let a = abs(floatPtr[i])
                    if a > maxAbs { maxAbs = a }
                }
            } else {
                let chL = min(max(0, channelOffset), channels - 1)
                let chR = (chL + 1 < channels) ? (chL + 1) : chL
                if count > 0 {
                    let startSlot = Int(w & mask)
                    let firstPart = min(count, capacityFrames - startSlot)
                    let secondPart = count - firstPart
                    var dst = base + startSlot * 2
                    for i in 0..<firstPart {
                        let l = floatPtr[i * channels + chL]
                        let r = floatPtr[i * channels + chR]
                        let al = abs(l)
                        let ar = abs(r)
                        if al > maxAbs { maxAbs = al }
                        if ar > maxAbs { maxAbs = ar }
                        dst[i * 2] = l
                        dst[i * 2 + 1] = r
                    }
                    if secondPart > 0 {
                        dst = base
                        for i in 0..<secondPart {
                            let idx = (firstPart + i) * channels
                            let l = floatPtr[idx + chL]
                            let r = floatPtr[idx + chR]
                            let al = abs(l)
                            let ar = abs(r)
                            if al > maxAbs { maxAbs = al }
                            if ar > maxAbs { maxAbs = ar }
                            dst[i * 2] = l
                            dst[i * 2 + 1] = r
                        }
                    }
                    producerWrite.value.store(w &+ UInt64(count), ordering: .releasing)
                }
                if count < frames {
                    for i in count..<frames {
                        let al = abs(floatPtr[i * channels + chL])
                        let ar = abs(floatPtr[i * channels + chR])
                        if al > maxAbs { maxAbs = al }
                        if ar > maxAbs { maxAbs = ar }
                    }
                }
            }
        } else {
            // Multiple AudioBuffers: supports both non-interleaved planar (1 ch/buffer)
            // and multi-stream interleaved layouts (e.g. two 2-ch stereo buffers).
            var totalChannels = 0
            for b in 0..<abl.count {
                totalChannels += Int(abl[b].mNumberChannels)
            }
            guard totalChannels > 0 else { return 0 }

            let chL = min(max(0, channelOffset), totalChannels - 1)
            let chR = (chL + 1 < totalChannels) ? (chL + 1) : chL

            var bufIdxL = 0
            var subL = 0
            var strideL = 1
            var bufIdxR = 0
            var subR = 0
            var strideR = 1
            var foundL = false
            var foundR = false
            var running = 0
            for b in 0..<abl.count {
                let chCount = Int(abl[b].mNumberChannels)
                guard chCount > 0 else { continue }
                if !foundL && chL < running + chCount {
                    bufIdxL = b
                    subL = chL - running
                    strideL = chCount
                    foundL = true
                }
                if !foundR && chR < running + chCount {
                    bufIdxR = b
                    subR = chR - running
                    strideR = chCount
                    foundR = true
                }
                if foundL && foundR { break }
                running += chCount
            }
            guard foundL, foundR,
                  let dataL = abl[bufIdxL].mData,
                  let dataR = abl[bufIdxR].mData else { return 0 }
            let ptrL = dataL.assumingMemoryBound(to: Float.self)
            let ptrR = dataR.assumingMemoryBound(to: Float.self)
            let maxL = Int(abl[bufIdxL].mDataByteSize) / (MemoryLayout<Float>.size * strideL)
            let maxR = Int(abl[bufIdxR].mDataByteSize) / (MemoryLayout<Float>.size * strideR)
            let frames = min(frameCount, min(maxL, maxR))
            guard frames > 0 else { return 0 }

            let (w, count) = reserveWriteFrames(frames)

            if count > 0 {
                let startSlot = Int(w & mask)
                let firstPart = min(count, capacityFrames - startSlot)
                let secondPart = count - firstPart

                if strideL == 1 && strideR == 1 {
                    var dst = base + startSlot * 2
                    for i in 0..<firstPart {
                        let l = ptrL[i]
                        let r = ptrR[i]
                        let al = abs(l)
                        let ar = abs(r)
                        if al > maxAbs { maxAbs = al }
                        if ar > maxAbs { maxAbs = ar }
                        dst[i * 2] = l
                        dst[i * 2 + 1] = r
                    }
                    if secondPart > 0 {
                        dst = base
                        let l2 = ptrL + firstPart
                        let r2 = ptrR + firstPart
                        for i in 0..<secondPart {
                            let l = l2[i]
                            let r = r2[i]
                            let al = abs(l)
                            let ar = abs(r)
                            if al > maxAbs { maxAbs = al }
                            if ar > maxAbs { maxAbs = ar }
                            dst[i * 2] = l
                            dst[i * 2 + 1] = r
                        }
                    }
                } else {
                    var dst = base + startSlot * 2
                    for i in 0..<firstPart {
                        let l = ptrL[i * strideL + subL]
                        let r = ptrR[i * strideR + subR]
                        let al = abs(l)
                        let ar = abs(r)
                        if al > maxAbs { maxAbs = al }
                        if ar > maxAbs { maxAbs = ar }
                        dst[i * 2] = l
                        dst[i * 2 + 1] = r
                    }
                    if secondPart > 0 {
                        dst = base
                        for i in 0..<secondPart {
                            let idx = firstPart + i
                            let l = ptrL[idx * strideL + subL]
                            let r = ptrR[idx * strideR + subR]
                            let al = abs(l)
                            let ar = abs(r)
                            if al > maxAbs { maxAbs = al }
                            if ar > maxAbs { maxAbs = ar }
                            dst[i * 2] = l
                            dst[i * 2 + 1] = r
                        }
                    }
                }
                producerWrite.value.store(w &+ UInt64(count), ordering: .releasing)
            }
            if count < frames {
                for i in count..<frames {
                    let al = abs(ptrL[i * strideL + subL])
                    let ar = abs(ptrR[i * strideR + subR])
                    if al > maxAbs { maxAbs = al }
                    if ar > maxAbs { maxAbs = ar }
                }
            }
        }

        return maxAbs
    }

    // MARK: - Consumer API (Render Thread Safe, Lock-Free, Allocation-Free)

    /// Reads up to `maxFrames` interleaved stereo frames into `destination`.
    /// If more than `maxLatencyFrames` are buffered, skips oldest unread frames to keep latency low.
    @inline(__always)
    public func readInterleavedStereo(
        into destination: UnsafeMutablePointer<Float>,
        maxFrames: Int,
        maxLatencyFrames: Int = 4_096
    ) -> Int {
        if pendingReset.exchange(false, ordering: .acquiring) {
            let wNow = producerWrite.value.load(ordering: .acquiring)
            consumerRead.value.store(wNow, ordering: .releasing)
            droppedFrames.store(0, ordering: .releasing)
            return 0
        }
        guard maxFrames > 0, let base = storage.baseAddress else { return 0 }
        let w = producerWrite.value.load(ordering: .acquiring)
        var r = consumerRead.value.load(ordering: .relaxed)
        var avail = w >= r ? (w &- r) : 0

        if maxLatencyFrames > 0 && avail > UInt64(maxLatencyFrames) {
            let skip = avail &- UInt64(maxLatencyFrames)
            r = r &+ skip
            avail = UInt64(maxLatencyFrames)
            droppedFrames.wrappingAdd(skip, ordering: .relaxed)
        }

        let toRead = min(UInt64(maxFrames), avail)
        if toRead == 0 {
            if r != consumerRead.value.load(ordering: .relaxed) {
                consumerRead.value.store(r, ordering: .releasing)
            }
            return 0
        }

        let count = Int(toRead)
        let startSlot = Int(r & mask)
        let firstPart = min(count, capacityFrames - startSlot)
        let secondPart = count - firstPart

        destination.update(from: base + startSlot * 2, count: firstPart * 2)
        if secondPart > 0 {
            (destination + firstPart * 2).update(from: base, count: secondPart * 2)
        }
        consumerRead.value.store(r &+ toRead, ordering: .releasing)
        return count
    }
}
