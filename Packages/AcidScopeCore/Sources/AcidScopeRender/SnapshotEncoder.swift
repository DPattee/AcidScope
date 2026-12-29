import CoreGraphics
import Foundation
import ImageIO
import Metal
import Synchronization
import UniformTypeIdentifiers

/// GPU-accelerated downscaler & JPEG encoder reading directly from `IOSurfacePool`.
/// Shares `MetalRenderContext`, reuses its staging `MTLTexture` across calls at the same dimensions,
/// and provides both synchronous and non-blocking async encoding for `/api/v1/snapshot.jpg` and WidgetKit.
public final class SnapshotEncoder: @unchecked Sendable {
    private struct CacheState: Sendable {
        var width: Int = 0
        var quality: Int = 0
        var generation: UInt64 = 0
        var timestamp: TimeInterval = 0
        var data: Data?
    }

    private struct StagingState: @unchecked Sendable {
        var width: Int = 0
        var height: Int = 0
        var texture: MTLTexture?
    }

    private struct Uniforms {
        var flipY: UInt32
    }

    public let surfacePool: IOSurfacePool
    public let minInterval: TimeInterval

    private let renderContext: MetalRenderContext
    private let pipelineState: MTLRenderPipelineState
    private let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private let encodeLock = Mutex<Void>(())
    private let stagingBox = Mutex<StagingState>(StagingState())
    private let cacheBox = Mutex<CacheState>(CacheState())

    public init?(surfacePool: IOSurfacePool, minInterval: TimeInterval = 0.5) {
        guard let ctx = MetalRenderContext.shared(for: surfacePool.device),
              let pipeline = ctx.snapshotPipeline() else {
            return nil
        }
        self.surfacePool = surfacePool
        self.minInterval = max(0.0, minInterval)
        self.renderContext = ctx
        self.pipelineState = pipeline
    }

    /// Encodes the latest completed frame from `surfacePool` as a JPEG image (synchronously).
    /// Returns cached data when called within `minInterval` for the same `(width, quality, generation)`.
    public func encodeJPEG(width requestedWidth: Int = 480, quality requestedQuality: Int = 75) -> Data? {
        let targetWidth = max(64, min(requestedWidth, 1920))
        let targetQuality = max(10, min(requestedQuality, 100))

        if let cached = cachedJPEG(width: targetWidth, quality: targetQuality) {
            return cached
        }

        guard let lease = surfacePool.acquireLatestTexture() else {
            return nil
        }
        defer { lease.release() }

        guard let data = encodeJPEG(
            from: lease.texture,
            width: targetWidth,
            quality: targetQuality,
            flipY: true
        ) else {
            return nil
        }

        storeCachedJPEG(data, width: targetWidth, quality: targetQuality, generation: lease.generation)
        return data
    }

    /// Non-blocking async variant for Swift Concurrency / HTTP handlers that awaits Metal GPU completion
    /// via `commandBuffer.addCompletedHandler` instead of blocking a cooperative worker thread.
    public func encodeJPEGAsync(width requestedWidth: Int = 480, quality requestedQuality: Int = 75) async -> Data? {
        let targetWidth = max(64, min(requestedWidth, 1920))
        let targetQuality = max(10, min(requestedQuality, 100))

        if let cached = cachedJPEG(width: targetWidth, quality: targetQuality) {
            return cached
        }

        guard let lease = surfacePool.acquireLatestTexture() else {
            return nil
        }

        let texture = lease.texture
        guard texture.width > 0, texture.height > 0 else {
            lease.release()
            return nil
        }

        let aspectRatio = Double(texture.height) / Double(texture.width)
        let targetHeight = max(2, Int((Double(targetWidth) * aspectRatio).rounded()))

        // Allocate a dedicated staging texture for non-blocking async encode so concurrent callers don't contend on encodeLock.
        guard let destTexture = makeStagingTexture(width: targetWidth, height: targetHeight),
              let commandBuffer = renderContext.commandQueue.makeCommandBuffer(),
              encodeDownscalePass(
                  commandBuffer: commandBuffer,
                  source: texture,
                  destination: destTexture,
                  flipY: true
              ) else {
            lease.release()
            return nil
        }

        let succeeded: Bool = await withCheckedContinuation { continuation in
            commandBuffer.addCompletedHandler { completed in
                lease.release()
                continuation.resume(returning: completed.status != .error)
            }
            commandBuffer.commit()
        }

        guard succeeded,
              let data = readbackAndCompressJPEG(
                  from: destTexture,
                  width: targetWidth,
                  height: targetHeight,
                  quality: targetQuality
              ) else {
            return nil
        }

        storeCachedJPEG(data, width: targetWidth, quality: targetQuality, generation: lease.generation)
        return data
    }

    /// Downscales an arbitrary Metal texture on the GPU and encodes it as JPEG.
    /// Exposed for direct orientation and encoding verification in unit tests.
    public func encodeJPEG(
        from texture: MTLTexture,
        width requestedWidth: Int = 480,
        quality requestedQuality: Int = 75,
        flipY: Bool = true
    ) -> Data? {
        guard texture.width > 0, texture.height > 0 else {
            return nil
        }

        let targetWidth = max(64, min(requestedWidth, 1920))
        let targetQuality = max(10, min(requestedQuality, 100))
        let aspectRatio = Double(texture.height) / Double(texture.width)
        let targetHeight = max(2, Int((Double(targetWidth) * aspectRatio).rounded()))

        return encodeLock.withLock { _ in
            guard let destTexture = reusableStagingTexture(width: targetWidth, height: targetHeight),
                  let commandBuffer = renderContext.commandQueue.makeCommandBuffer(),
                  encodeDownscalePass(
                      commandBuffer: commandBuffer,
                      source: texture,
                      destination: destTexture,
                      flipY: flipY
                  ) else {
                return nil
            }

            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            guard commandBuffer.status != .error else {
                return nil
            }

            return readbackAndCompressJPEG(
                from: destTexture,
                width: targetWidth,
                height: targetHeight,
                quality: targetQuality
            )
        }
    }

    public func invalidateCache() {
        cacheBox.withLock { $0 = CacheState() }
    }

    // MARK: - Internals

    private func cachedJPEG(width: Int, quality: Int) -> Data? {
        guard minInterval > 0 else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        let currentGen = surfacePool.currentGeneration
        return cacheBox.withLock { state -> Data? in
            guard let data = state.data,
                  state.width == width,
                  state.quality == quality,
                  state.generation == currentGen,
                  (now - state.timestamp) < minInterval else {
                return nil
            }
            return data
        }
    }

    private func storeCachedJPEG(_ data: Data, width: Int, quality: Int, generation: UInt64) {
        let encodedAt = ProcessInfo.processInfo.systemUptime
        cacheBox.withLock { state in
            state.width = width
            state.quality = quality
            state.generation = generation
            state.timestamp = encodedAt
            state.data = data
        }
    }

    private func makeStagingTexture(width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget]
        return renderContext.device.makeTexture(descriptor: descriptor)
    }

    private struct BoxedTexture: @unchecked Sendable {
        let texture: MTLTexture
    }

    private func reusableStagingTexture(width: Int, height: Int) -> MTLTexture? {
        stagingBox.withLock { state -> BoxedTexture? in
            if let existing = state.texture, state.width == width, state.height == height {
                return BoxedTexture(texture: existing)
            }
            guard let created = makeStagingTexture(width: width, height: height) else { return nil }
            state.width = width
            state.height = height
            state.texture = created
            return BoxedTexture(texture: created)
        }?.texture
    }

    private func encodeDownscalePass(
        commandBuffer: MTLCommandBuffer,
        source: MTLTexture,
        destination: MTLTexture,
        flipY: Bool
    ) -> Bool {
        let passDescriptor = MTLRenderPassDescriptor()
        passDescriptor.colorAttachments[0].texture = destination
        // Fullscreen triangle overwrites all destination pixels, skipping the tile clear.
        passDescriptor.colorAttachments[0].loadAction = .dontCare
        passDescriptor.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return false
        }

        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentSamplerState(renderContext.linearSampler, index: 0)
        var uniforms = Uniforms(flipY: flipY ? 1 : 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    private func readbackAndCompressJPEG(
        from destTexture: MTLTexture,
        width: Int,
        height: Int,
        quality: Int
    ) -> Data? {
        let bytesPerRow = width * 4
        var pixelBytes = Data(count: bytesPerRow * height)
        pixelBytes.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            destTexture.getBytes(
                baseAddress,
                bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0
            )
        }

        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let provider = CGDataProvider(data: pixelBytes as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: bytesPerRow,
                  space: srgbColorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            return nil
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: Double(quality) / 100.0
        ]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }
}
