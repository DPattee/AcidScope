import Foundation
import IOSurface
import Metal
import Synchronization

/// Zero-copy Metal texture pool backed by `ProjectMOffscreenEngine`'s triple-buffered `IOSurface`s.
/// Safe for concurrent reads from multiple `MTKView` instances (Control mini-preview + Visualizer Window).
public final class IOSurfacePool: @unchecked Sendable {
    public struct TextureSnapshot: @unchecked Sendable {
        public let texture: MTLTexture
        public let width: Int
        public let height: Int
        public let generation: UInt64
        public let slot: Int
    }

    private struct PoolState: @unchecked Sendable {
        var textures: [MTLTexture] = []
        var width: Int = 0
        var height: Int = 0
        var generation: UInt64 = 0
    }

    public let device: MTLDevice
    private let stateBox = Mutex<PoolState>(PoolState())
    private let latestSlot = Atomic<Int>(-1)

    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device else { return nil }
        self.device = device
    }

    public var currentGeneration: UInt64 {
        stateBox.withLock { $0.generation }
    }

    /// Rebuilds the 3 zero-copy `MTLTexture` wrappers when the engine allocates or resizes its `IOSurface` pool.
    public func updateSurfaces(from engine: ProjectMOffscreenEngine) {
        let gen = engine.generation
        let w = engine.width
        let h = engine.height
        guard w > 0, h > 0 else { return }

        let existingGen = stateBox.withLock { $0.generation }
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

        stateBox.withLock { state in
            state.textures = built
            state.width = w
            state.height = h
            state.generation = gen
        }
        latestSlot.store(-1, ordering: .releasing)
    }

    /// Publishes a completed render slot for lock-free Metal readers.
    public func publish(slot: Int) {
        latestSlot.store(slot, ordering: .releasing)
    }

    /// Returns the most recently completed zero-copy `MTLTexture`, or `nil` before the first frame completes.
    public func latestTexture() -> TextureSnapshot? {
        let slot = latestSlot.load(ordering: .acquiring)
        guard slot >= 0 else { return nil }
        return stateBox.withLock { state in
            guard slot < state.textures.count else { return nil }
            return TextureSnapshot(
                texture: state.textures[slot],
                width: state.width,
                height: state.height,
                generation: state.generation,
                slot: slot
            )
        }
    }

    /// Clears references to textures on shutdown.
    public func clear() {
        latestSlot.store(-1, ordering: .releasing)
        stateBox.withLock { state in
            state.textures.removeAll()
            state.width = 0
            state.height = 0
            state.generation = 0
        }
    }
}
