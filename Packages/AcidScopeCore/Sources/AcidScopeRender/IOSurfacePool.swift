import Foundation
import IOSurface
import Metal
import Synchronization

/// Zero-copy Metal texture pool backed by `ProjectMOffscreenEngine`'s quad-buffered `IOSurface`s.
/// Safe for concurrent reads from multiple `MTKView` instances (Control mini-preview + Visualizer Window),
/// NDI video send, and `SnapshotEncoder` with ref-counted reader leases preventing OpenGL from overwriting
/// any slot still sampled by Metal.
public final class IOSurfacePool: @unchecked Sendable {
    public struct TextureSnapshot: @unchecked Sendable {
        public let texture: MTLTexture
        public let width: Int
        public let height: Int
        public let generation: UInt64
        public let slot: Int
        public let frameSequence: UInt64
    }

    /// Ref-counted lease keeping a pool slot protected from OpenGL overwrite until Metal finishes reading it.
    public final class TextureLease: @unchecked Sendable {
        public let texture: MTLTexture
        public let width: Int
        public let height: Int
        public let generation: UInt64
        public let slot: Int
        public let frameSequence: UInt64

        private weak var pool: IOSurfacePool?
        private let released = Atomic<Bool>(false)

        fileprivate init(
            pool: IOSurfacePool,
            texture: MTLTexture,
            width: Int,
            height: Int,
            generation: UInt64,
            slot: Int,
            frameSequence: UInt64
        ) {
            self.pool = pool
            self.texture = texture
            self.width = width
            self.height = height
            self.generation = generation
            self.slot = slot
            self.frameSequence = frameSequence
        }

        public func release() {
            guard released.compareExchange(
                expected: false,
                desired: true,
                ordering: .acquiringAndReleasing
            ).exchanged else {
                return
            }
            pool?.releaseLease(slot: slot, generation: generation)
        }

        deinit {
            release()
        }
    }

    public let device: MTLDevice
    private let condition = NSCondition()
    private var textures: [MTLTexture] = []
    private var readerCounts: [Int] = []
    private var width: Int = 0
    private var height: Int = 0
    private var generation: UInt64 = 0
    private var latestSlot: Int = -1
    private var writingSlot: Int = -1
    private var lastWrittenSlot: Int = -1
    private var frameSequence: UInt64 = 0

    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device else { return nil }
        self.device = device
    }

    public var currentGeneration: UInt64 {
        condition.lock()
        defer { condition.unlock() }
        return generation
    }

    public var currentDimensions: (width: Int, height: Int) {
        condition.lock()
        defer { condition.unlock() }
        return (width, height)
    }

    /// Rebuilds the zero-copy `MTLTexture` wrappers when the engine allocates or resizes its `IOSurface` pool.
    /// Pass `initialPublishedSlot` (e.g. `0`) after rendering a frame into that slot for zero-flicker resize swaps.
    public func updateSurfaces(from engine: ProjectMOffscreenEngine, initialPublishedSlot: Int = -1) {
        let gen = engine.generation
        let w = engine.width
        let h = engine.height
        guard w > 0, h > 0 else { return }

        condition.lock()
        let existingGen = generation
        condition.unlock()
        if existingGen == gen { return }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead]

        var built: [MTLTexture] = []
        built.reserveCapacity(ProjectMOffscreenEngine.poolSize)
        for slot in 0..<ProjectMOffscreenEngine.poolSize {
            guard let surface = engine.ioSurface(at: slot),
                  let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0) else {
                return
            }
            built.append(texture)
        }

        condition.lock()
        textures = built
        readerCounts = Array(repeating: 0, count: built.count)
        width = w
        height = h
        generation = gen
        let validInitial = (0..<built.count).contains(initialPublishedSlot) ? initialPublishedSlot : -1
        latestSlot = validInitial
        lastWrittenSlot = validInitial
        if validInitial >= 0 {
            frameSequence &+= 1
        }
        writingSlot = -1
        condition.broadcast()
        condition.unlock()
    }

    /// Claims the next pool slot that is neither the latest published slot, currently being written,
    /// nor held by any active Metal GPU reader lease, using a monotonic deadline immune to wall-clock jumps.
    public func claimWritableSlot(timeoutSeconds: TimeInterval = 0.05) -> Int? {
        let timeoutNanos = UInt64(max(0, timeoutSeconds) * 1_000_000_000.0)
        let deadlineNanos = DispatchTime.now().uptimeNanoseconds &+ timeoutNanos

        condition.lock()
        defer { condition.unlock() }

        while !textures.isEmpty {
            if let freeSlot = findWritableSlotLocked() {
                writingSlot = freeSlot
                return freeSlot
            }
            let nowNanos = DispatchTime.now().uptimeNanoseconds
            if nowNanos >= deadlineNanos {
                return nil
            }
            let remainingSec = Double(deadlineNanos &- nowNanos) / 1_000_000_000.0
            condition.wait(until: Date(timeIntervalSinceNow: min(remainingSec, 0.05)))
        }
        return nil
    }

    /// Releases a claimed write slot if rendering failed or was cancelled before publishing.
    public func abandonWriteSlot(_ slot: Int) {
        condition.lock()
        if writingSlot == slot {
            writingSlot = -1
            condition.broadcast()
        }
        condition.unlock()
    }

    /// Publishes a completed render slot for Metal readers.
    public func publish(slot: Int) {
        condition.lock()
        guard slot >= 0 && slot < textures.count else {
            condition.unlock()
            return
        }
        latestSlot = slot
        lastWrittenSlot = slot
        frameSequence &+= 1
        if writingSlot == slot {
            writingSlot = -1
        }
        condition.broadcast()
        condition.unlock()
    }

    /// Acquires a ref-counted lease on the most recently completed zero-copy `MTLTexture`.
    /// Call `release()` in the Metal command buffer completion handler (also automatically released in `deinit`).
    public func acquireLatestTexture() -> TextureLease? {
        condition.lock()
        defer { condition.unlock() }
        guard latestSlot >= 0 && latestSlot < textures.count else { return nil }
        readerCounts[latestSlot] += 1
        return TextureLease(
            pool: self,
            texture: textures[latestSlot],
            width: width,
            height: height,
            generation: generation,
            slot: latestSlot,
            frameSequence: frameSequence
        )
    }

    /// Returns the most recently completed zero-copy `MTLTexture`, or `nil` before the first frame completes.
    public func latestTexture() -> TextureSnapshot? {
        condition.lock()
        defer { condition.unlock() }
        guard latestSlot >= 0 && latestSlot < textures.count else { return nil }
        return TextureSnapshot(
            texture: textures[latestSlot],
            width: width,
            height: height,
            generation: generation,
            slot: latestSlot,
            frameSequence: frameSequence
        )
    }

    /// Clears references to textures on shutdown.
    public func clear() {
        condition.lock()
        textures.removeAll()
        readerCounts.removeAll()
        width = 0
        height = 0
        generation = 0
        latestSlot = -1
        writingSlot = -1
        lastWrittenSlot = -1
        condition.broadcast()
        condition.unlock()
    }

    private func releaseLease(slot: Int, generation leaseGeneration: UInt64) {
        condition.lock()
        if generation == leaseGeneration && slot >= 0 && slot < readerCounts.count {
            readerCounts[slot] = max(0, readerCounts[slot] - 1)
            if readerCounts[slot] == 0 {
                condition.broadcast()
            }
        }
        condition.unlock()
    }

    private func findWritableSlotLocked() -> Int? {
        let count = textures.count
        guard count > 0 else { return nil }
        let start = lastWrittenSlot >= 0 ? (lastWrittenSlot + 1) % count : 0
        for offset in 0..<count {
            let idx = (start + offset) % count
            if idx != latestSlot && idx != writingSlot && readerCounts[idx] == 0 {
                return idx
            }
        }
        return nil
    }
}
