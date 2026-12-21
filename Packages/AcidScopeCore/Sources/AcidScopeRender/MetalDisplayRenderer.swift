import AppKit
import Foundation
import Metal
import MetalKit
import Synchronization

public enum AspectScalingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case aspectFill
    case aspectFit
    case stretch

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .aspectFill: return "Fill"
        case .aspectFit: return "Fit"
        case .stretch: return "Stretch"
        }
    }
}

/// Zero-copy Metal renderer displaying `IOSurfacePool`'s latest `MTLTexture` inside any `MTKView`.
/// Performs vertical Y-flip (OpenGL bottom-left -> Metal top-left) and aspect scaling in a single pass.
public final class MetalDisplayRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    private struct Uniforms {
        var scale: SIMD2<Float>
    }

    private let surfacePool: IOSurfacePool
    private let commandQueue: MTLCommandQueue?
    private let pipelineState: MTLRenderPipelineState?
    private let samplerState: MTLSamplerState?
    private let scalingModeBox: Mutex<AspectScalingMode>
    private let inFlightSemaphore = DispatchSemaphore(value: 3)
    private let onDrawableSizeChanged: (@MainActor @Sendable (CGSize, NSScreen?) -> Void)?
    private let onDidPresentFrame: (@Sendable () -> Void)?

    public var scalingMode: AspectScalingMode {
        get { scalingModeBox.withLock { $0 } }
        set { scalingModeBox.withLock { $0 = newValue } }
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    struct DisplayUniforms {
        float2 scale;
    };

    vertex VertexOut acidscope_fullscreen_vs(uint vid [[vertex_id]],
                                             constant DisplayUniforms &u [[buffer(0)]]) {
        // Fullscreen triangle covering NDC [-1, 1]
        float2 pos = float2((vid == 1) ? 3.0 : -1.0,
                            (vid == 2) ? 3.0 : -1.0);
        float2 uv = float2((pos.x + 1.0) * 0.5,
                           1.0 - (pos.y + 1.0) * 0.5); // Y-flip from GL bottom-left
        VertexOut out;
        out.position = float4(pos * u.scale, 0.0, 1.0);
        out.uv = uv;
        return out;
    }

    fragment float4 acidscope_fullscreen_fs(VertexOut in [[stage_in]],
                                            texture2d<float, access::sample> tex [[texture(0)]],
                                            sampler samp [[sampler(0)]]) {
        if (in.uv.x < 0.0 || in.uv.x > 1.0 || in.uv.y < 0.0 || in.uv.y > 1.0) {
            return float4(0.0, 0.0, 0.0, 1.0);
        }
        float4 c = tex.sample(samp, in.uv);
        return float4(c.rgb, 1.0);
    }
    """

    public init(
        surfacePool: IOSurfacePool,
        scalingMode: AspectScalingMode = .aspectFill,
        onDrawableSizeChanged: (@MainActor @Sendable (CGSize, NSScreen?) -> Void)? = nil,
        onDidPresentFrame: (@Sendable () -> Void)? = nil
    ) {
        self.surfacePool = surfacePool
        self.scalingModeBox = Mutex(scalingMode)
        self.onDrawableSizeChanged = onDrawableSizeChanged
        self.onDidPresentFrame = onDidPresentFrame
        let device = surfacePool.device
        self.commandQueue = device.makeCommandQueue()

        let samplerDesc = MTLSamplerDescriptor()
        samplerDesc.minFilter = .linear
        samplerDesc.magFilter = .linear
        samplerDesc.sAddressMode = .clampToEdge
        samplerDesc.tAddressMode = .clampToEdge
        self.samplerState = device.makeSamplerState(descriptor: samplerDesc)

        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: "acidscope_fullscreen_vs")
            desc.fragmentFunction = library.makeFunction(name: "acidscope_fullscreen_fs")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            self.pipelineState = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            print("[MetalDisplayRenderer] Failed to compile shader pipeline: \(error)")
            self.pipelineState = nil
        }
        super.init()
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if size.width >= 16 && size.height >= 16 {
            onDrawableSizeChanged?(size, view.window?.screen)
        }
    }

    public func draw(in view: MTKView) {
        guard view.drawableSize.width >= 1 && view.drawableSize.height >= 1 else {
            return
        }
        guard inFlightSemaphore.wait(timeout: .now()) == .success else {
            return
        }

        var committed = false
        var lease: IOSurfacePool.TextureLease?
        let semaphore = inFlightSemaphore
        defer {
            if !committed {
                lease?.release()
                semaphore.signal()
            }
        }

        guard let drawable = view.currentDrawable,
              let rpd = view.currentRenderPassDescriptor,
              let commandQueue,
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return
        }

        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else {
            return
        }

        lease = surfacePool.acquireLatestTexture()
        if let pipelineState,
           let samplerState,
           let activeLease = lease {
            let drawableSize = view.drawableSize
            let scale = Self.aspectScale(
                sourceWidth: Double(activeLease.width),
                sourceHeight: Double(activeLease.height),
                targetWidth: Double(max(drawableSize.width, 1)),
                targetHeight: Double(max(drawableSize.height, 1)),
                mode: scalingMode
            )
            var uniforms = Uniforms(scale: scale)

            encoder.setRenderPipelineState(pipelineState)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 0)
            encoder.setFragmentTexture(activeLease.texture, index: 0)
            encoder.setFragmentSamplerState(samplerState, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        encoder.endEncoding()

        let completedLease = lease
        commandBuffer.addCompletedHandler { _ in
            completedLease?.release()
            semaphore.signal()
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        committed = true
        onDidPresentFrame?()
    }

    private static func aspectScale(
        sourceWidth: Double,
        sourceHeight: Double,
        targetWidth: Double,
        targetHeight: Double,
        mode: AspectScalingMode
    ) -> SIMD2<Float> {
        guard mode != .stretch, sourceWidth > 0, sourceHeight > 0, targetWidth > 0, targetHeight > 0 else {
            return SIMD2<Float>(1, 1)
        }
        let srcAspect = sourceWidth / sourceHeight
        let dstAspect = targetWidth / targetHeight

        switch mode {
        case .aspectFit:
            if srcAspect > dstAspect {
                return SIMD2<Float>(1, Float(dstAspect / srcAspect))
            } else {
                return SIMD2<Float>(Float(srcAspect / dstAspect), 1)
            }
        case .aspectFill:
            if srcAspect > dstAspect {
                return SIMD2<Float>(Float(srcAspect / dstAspect), 1)
            } else {
                return SIMD2<Float>(1, Float(dstAspect / srcAspect))
            }
        case .stretch:
            return SIMD2<Float>(1, 1)
        }
    }
}
