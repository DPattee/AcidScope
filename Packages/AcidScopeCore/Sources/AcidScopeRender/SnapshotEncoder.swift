import CoreGraphics
import Foundation
import ImageIO
import Metal
import Synchronization
import UniformTypeIdentifiers

/// GPU-accelerated downscaler & JPEG encoder reading directly from `IOSurfacePool`.
/// Applies vertical Y-flip in the Metal pass so OpenGL bottom-left `IOSurface` frames
/// export right-side-up for `/api/v1/snapshot.jpg` and WidgetKit previews.
public final class SnapshotEncoder: @unchecked Sendable {
    private struct CacheState: Sendable {
        var width: Int = 0
        var quality: Int = 0
        var generation: UInt64 = 0
        var timestamp: TimeInterval = 0
        var data: Data?
    }

    private struct Uniforms {
        var flipY: UInt32
    }

    public let surfacePool: IOSurfacePool
    public let minInterval: TimeInterval

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue?
    private let pipelineState: MTLRenderPipelineState?
    private let samplerState: MTLSamplerState?
    private let encodeLock = Mutex<Void>(())
    private let cacheBox = Mutex<CacheState>(CacheState())

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    struct SnapshotUniforms {
        uint flipY;
    };

    vertex VertexOut snapshotVertex(uint vertexID [[vertex_id]]) {
        constexpr float2 positions[3] = {
            float2(-1.0, -1.0),
            float2( 3.0, -1.0),
            float2(-1.0,  3.0)
        };
        float2 pos = positions[vertexID];
        VertexOut out;
        out.position = float4(pos, 0.0, 1.0);
        // (0,0) = top-left of destination render target (row 0 in getBytes / CGImage)
        out.uv = float2((pos.x + 1.0) * 0.5, (1.0 - pos.y) * 0.5);
        return out;
    }

    fragment float4 snapshotFragment(
        VertexOut in [[stage_in]],
        texture2d<float, access::sample> sourceTex [[texture(0)]],
        sampler linearSampler [[sampler(0)]],
        constant SnapshotUniforms &uniforms [[buffer(0)]]
    ) {
        float v = uniforms.flipY != 0 ? (1.0 - in.uv.y) : in.uv.y;
        float4 color = sourceTex.sample(linearSampler, float2(in.uv.x, v));
        return float4(color.rgb, 1.0);
    }
    """

    public init?(surfacePool: IOSurfacePool, minInterval: TimeInterval = 0.5) {
        self.surfacePool = surfacePool
        self.minInterval = max(0.0, minInterval)
        self.device = surfacePool.device
        self.commandQueue = device.makeCommandQueue()

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: Self.shaderSource, options: nil)
        } catch {
            return nil
        }

        guard let vertexFunc = library.makeFunction(name: "snapshotVertex"),
              let fragmentFunc = library.makeFunction(name: "snapshotFragment") else {
            return nil
        }

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = vertexFunc
        pipelineDescriptor.fragmentFunction = fragmentFunc
        pipelineDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm

        guard let pipeline = try? device.makeRenderPipelineState(descriptor: pipelineDescriptor) else {
            return nil
        }
        self.pipelineState = pipeline

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        self.samplerState = device.makeSamplerState(descriptor: samplerDescriptor)
    }

    /// Encodes the latest completed frame from `surfacePool` as a JPEG image.
    /// Returns cached data when called within `minInterval` for the same `(width, quality, generation)`.
    public func encodeJPEG(width requestedWidth: Int = 480, quality requestedQuality: Int = 75) -> Data? {
        let targetWidth = max(64, min(requestedWidth, 1920))
        let targetQuality = max(10, min(requestedQuality, 100))
        let now = ProcessInfo.processInfo.systemUptime
        let currentGen = surfacePool.currentGeneration

        if minInterval > 0 {
            if let cached = cacheBox.withLock({ state -> Data? in
                guard let data = state.data,
                      state.width == targetWidth,
                      state.quality == targetQuality,
                      state.generation == currentGen,
                      (now - state.timestamp) < minInterval else {
                    return nil
                }
                return data
            }) {
                return cached
            }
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

        let encodedAt = ProcessInfo.processInfo.systemUptime
        cacheBox.withLock { state in
            state.width = targetWidth
            state.quality = targetQuality
            state.generation = lease.generation
            state.timestamp = encodedAt
            state.data = data
        }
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
        guard let commandQueue,
              let pipelineState,
              let samplerState,
              texture.width > 0,
              texture.height > 0 else {
            return nil
        }

        let targetWidth = max(64, min(requestedWidth, 1920))
        let targetQuality = max(10, min(requestedQuality, 100))
        let aspectRatio = Double(texture.height) / Double(texture.width)
        let targetHeight = max(2, Int((Double(targetWidth) * aspectRatio).rounded()))

        return encodeLock.withLock { _ in
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: targetWidth,
                height: targetHeight,
                mipmapped: false
            )
            descriptor.storageMode = .shared
            descriptor.usage = [.renderTarget]

            guard let destTexture = device.makeTexture(descriptor: descriptor),
                  let commandBuffer = commandQueue.makeCommandBuffer() else {
                return nil
            }

            let passDescriptor = MTLRenderPassDescriptor()
            passDescriptor.colorAttachments[0].texture = destTexture
            passDescriptor.colorAttachments[0].loadAction = .clear
            passDescriptor.colorAttachments[0].storeAction = .store
            passDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
                return nil
            }

            encoder.setRenderPipelineState(pipelineState)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentSamplerState(samplerState, index: 0)
            var uniforms = Uniforms(flipY: flipY ? 1 : 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()

            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            if commandBuffer.status == .error {
                return nil
            }

            let bytesPerPixel = 4
            let bytesPerRow = targetWidth * bytesPerPixel
            var pixelBytes = Data(count: bytesPerRow * targetHeight)
            pixelBytes.withUnsafeMutableBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else { return }
                destTexture.getBytes(
                    baseAddress,
                    bytesPerRow: bytesPerRow,
                    from: MTLRegionMake2D(0, 0, targetWidth, targetHeight),
                    mipmapLevel: 0
                )
            }

            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
            guard let provider = CGDataProvider(data: pixelBytes as CFData),
                  let cgImage = CGImage(
                      width: targetWidth,
                      height: targetHeight,
                      bitsPerComponent: 8,
                      bitsPerPixel: 32,
                      bytesPerRow: bytesPerRow,
                      space: CGColorSpaceCreateDeviceRGB(),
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
                kCGImageDestinationLossyCompressionQuality: Double(targetQuality) / 100.0
            ]
            CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                return nil
            }
            return output as Data
        }
    }

    public func invalidateCache() {
        cacheBox.withLock { $0 = CacheState() }
    }
}
