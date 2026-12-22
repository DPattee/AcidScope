import CoreAudio
import Foundation
import Synchronization

/// Lock-free, allocation-free Single-Producer Single-Consumer (SPSC) ring buffer
/// storing interleaved Float32 stereo PCM frames (`LRLRLR...`).
///
/// Strict TSan ownership rules:
/// - **Producer** exclusively writes `writeIndex` (`.releasing`) and reads `readIndex` (`.acquiring`).
/// - **Consumer** exclusively writes `readIndex` (`.releasing`) and reads `writeIndex` (`.acquiring`).
public final class LockFreeAudioRingBuffer: @unchecked Sendable {
    public let capacityFrames: Int
    private let mask: UInt64
    private let storage: UnsafeMutableBufferPointer<Float>
    private let writeIndex = Atomic<UInt64>(0)
    private let readIndex = Atomic<UInt64>(0)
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

    public var availableFrames: Int {
        let w = writeIndex.load(ordering: .acquiring)
        let r = readIndex.load(ordering: .acquiring)
        return Int(w &- r)
    }

    public var droppedFrameCount: UInt64 {
        droppedFrames.load(ordering: .acquiring)
    }

    /// Resets the buffer by advancing `readIndex` to `writeIndex` (consumer-safe; call while stopped or from consumer).
    public func reset() {
        let w = writeIndex.load(ordering: .acquiring)
        readIndex.store(w, ordering: .releasing)
        droppedFrames.store(0, ordering: .releasing)
    }

    /// Requests that the consumer thread discard all buffered unread frames on its next read.
    /// Safe to call from any thread without violating single-consumer `readIndex` ownership.
    public func requestReset() {
        pendingReset.store(true, ordering: .releasing)
    }

    // MARK: - Producer API (Real-Time Safe, Lock-Free, Allocation-Free)

    @inline(__always)
    public func writeInterleavedStereo(_ samples: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0, let base = storage.baseAddress else { return }
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        let used = w &- r
        let free = UInt64(capacityFrames) &- min(used, UInt64(capacityFrames))
        let toWrite = min(UInt64(frameCount), free)
        if toWrite < UInt64(frameCount) {
            droppedFrames.wrappingAdd(UInt64(frameCount) &- toWrite, ordering: .relaxed)
        }
        guard toWrite > 0 else { return }

        let count = Int(toWrite)
        let startSlot = Int(w & mask)
        let firstPart = min(count, capacityFrames - startSlot)
        let secondPart = count - firstPart

        (base + startSlot * 2).update(from: samples, count: firstPart * 2)
        if secondPart > 0 {
            base.update(from: samples + firstPart * 2, count: secondPart * 2)
        }
        writeIndex.store(w &+ toWrite, ordering: .releasing)
    }

    @inline(__always)
    public func writePlanarStereo(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0, let base = storage.baseAddress else { return }
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        let used = w &- r
        let free = UInt64(capacityFrames) &- min(used, UInt64(capacityFrames))
        let toWrite = min(UInt64(frameCount), free)
        if toWrite < UInt64(frameCount) {
            droppedFrames.wrappingAdd(UInt64(frameCount) &- toWrite, ordering: .relaxed)
        }
        guard toWrite > 0 else { return }

        let count = Int(toWrite)
        for i in 0..<count {
            let slot = Int((w &+ UInt64(i)) & mask)
            base[slot * 2] = left[i]
            base[slot * 2 + 1] = right[i]
        }
        writeIndex.store(w &+ toWrite, ordering: .releasing)
    }

    @inline(__always)
    public func writeMono(_ samples: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0, let base = storage.baseAddress else { return }
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        let used = w &- r
        let free = UInt64(capacityFrames) &- min(used, UInt64(capacityFrames))
        let toWrite = min(UInt64(frameCount), free)
        if toWrite < UInt64(frameCount) {
            droppedFrames.wrappingAdd(UInt64(frameCount) &- toWrite, ordering: .relaxed)
        }
        guard toWrite > 0 else { return }

        let count = Int(toWrite)
        for i in 0..<count {
            let slot = Int((w &+ UInt64(i)) & mask)
            let s = samples[i]
            base[slot * 2] = s
            base[slot * 2 + 1] = s
        }
        writeIndex.store(w &+ toWrite, ordering: .releasing)
    }

    /// Writes interleaved or non-interleaved Float32 samples from a Core Audio `AudioBufferList`
    /// with zero allocations and zero locks.
    /// - Returns: The peak absolute sample value observed in the incoming buffer (useful for silence watchdogs).
    @discardableResult
    @inline(__always)
    public func writeAudioBufferList(
        _ bufferList: UnsafePointer<AudioBufferList>,
        frameCount: Int,
        channelOffset: Int = 0
    ) -> Float {
        guard frameCount > 0 else { return 0 }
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

            if channels == 1 {
                for i in 0..<frames {
                    let v = abs(floatPtr[i])
                    if v > maxAbs { maxAbs = v }
                }
                writeMono(floatPtr, frameCount: frames)
            } else if channels == 2 && channelOffset == 0 {
                let sampleCount = frames * 2
                for i in 0..<sampleCount {
                    let v = abs(floatPtr[i])
                    if v > maxAbs { maxAbs = v }
                }
                writeInterleavedStereo(floatPtr, frameCount: frames)
            } else {
                // Multi-channel interleaved extraction without heap allocation
                guard let base = storage.baseAddress else { return 0 }
                let w = writeIndex.load(ordering: .relaxed)
                let r = readIndex.load(ordering: .acquiring)
                let used = w &- r
                let free = UInt64(capacityFrames) &- min(used, UInt64(capacityFrames))
                let toWrite = min(UInt64(frames), free)
                if toWrite < UInt64(frames) {
                    droppedFrames.wrappingAdd(UInt64(frames) &- toWrite, ordering: .relaxed)
                }
                let chL = min(max(0, channelOffset), channels - 1)
                let chR = (chL + 1 < channels) ? (chL + 1) : chL
                let count = Int(toWrite)
                for i in 0..<count {
                    let l = floatPtr[i * channels + chL]
                    let right = floatPtr[i * channels + chR]
                    let al = abs(l)
                    let ar = abs(right)
                    if al > maxAbs { maxAbs = al }
                    if ar > maxAbs { maxAbs = ar }
                    let slot = Int((w &+ UInt64(i)) & mask)
                    base[slot * 2] = l
                    base[slot * 2 + 1] = right
                }
                if toWrite > 0 {
                    writeIndex.store(w &+ toWrite, ordering: .releasing)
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

            if strideL == 1 && strideR == 1 {
                for i in 0..<frames {
                    let al = abs(ptrL[i])
                    let ar = abs(ptrR[i])
                    if al > maxAbs { maxAbs = al }
                    if ar > maxAbs { maxAbs = ar }
                }
                if chL == chR {
                    writeMono(ptrL, frameCount: frames)
                } else {
                    writePlanarStereo(left: ptrL, right: ptrR, frameCount: frames)
                }
            } else {
                guard let base = storage.baseAddress else { return 0 }
                let w = writeIndex.load(ordering: .relaxed)
                let r = readIndex.load(ordering: .acquiring)
                let used = w &- r
                let free = UInt64(capacityFrames) &- min(used, UInt64(capacityFrames))
                let toWrite = min(UInt64(frames), free)
                if toWrite < UInt64(frames) {
                    droppedFrames.wrappingAdd(UInt64(frames) &- toWrite, ordering: .relaxed)
                }
                let count = Int(toWrite)
                for i in 0..<count {
                    let l = ptrL[i * strideL + subL]
                    let right = ptrR[i * strideR + subR]
                    let al = abs(l)
                    let ar = abs(right)
                    if al > maxAbs { maxAbs = al }
                    if ar > maxAbs { maxAbs = ar }
                    let slot = Int((w &+ UInt64(i)) & mask)
                    base[slot * 2] = l
                    base[slot * 2 + 1] = right
                }
                if toWrite > 0 {
                    writeIndex.store(w &+ toWrite, ordering: .releasing)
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
            let wNow = writeIndex.load(ordering: .acquiring)
            readIndex.store(wNow, ordering: .releasing)
            droppedFrames.store(0, ordering: .releasing)
            return 0
        }
        guard maxFrames > 0, let base = storage.baseAddress else { return 0 }
        let w = writeIndex.load(ordering: .acquiring)
        var r = readIndex.load(ordering: .relaxed)
        var avail = w &- r

        if maxLatencyFrames > 0 && avail > UInt64(maxLatencyFrames) {
            let skip = avail &- UInt64(maxLatencyFrames)
            r = r &+ skip
            avail = UInt64(maxLatencyFrames)
            droppedFrames.wrappingAdd(skip, ordering: .relaxed)
        }

        let toRead = min(UInt64(maxFrames), avail)
        if toRead == 0 {
            if r != readIndex.load(ordering: .relaxed) {
                readIndex.store(r, ordering: .releasing)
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
        readIndex.store(r &+ toRead, ordering: .releasing)
        return count
    }
}
