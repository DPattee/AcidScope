import Foundation
import Metal
import Synchronization

/// Shared per-`MTLDevice` resource context providing a single `MTLCommandQueue`,
/// linear clamp-to-edge `MTLSamplerState`, and lazily compiled shader pipelines shared across
/// `MetalDisplayRenderer`, `MetalUYVYConverter`, and `SnapshotEncoder`.
public final class MetalRenderContext: @unchecked Sendable {
    public struct ConverterVariantKey: Hashable, Sendable {
        public let isBGRA: Bool
        public let flipY: Bool
        public let hudEnabled: Bool

        public init(isBGRA: Bool, flipY: Bool, hudEnabled: Bool) {
            self.isBGRA = isBGRA
            self.flipY = flipY
            self.hudEnabled = hudEnabled
        }
    }

    private struct UncheckedSendable<T>: @unchecked Sendable {
        let value: T
    }

    private struct CacheState: @unchecked Sendable {
        var displayPipeline: MTLRenderPipelineState?
        var snapshotPipeline: MTLRenderPipelineState?
        var converterLibrary: MTLLibrary?
        var converterPipelines: [ConverterVariantKey: MTLComputePipelineState] = [:]
    }

    private static let sharedByRegistryID = Mutex<[UInt64: MetalRenderContext]>([:])

    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let linearSampler: MTLSamplerState
    private let fallbackHUDTexture: MTLTexture
    private let cacheBox = Mutex<CacheState>(CacheState())

    /// Returns a process-shared `MetalRenderContext` for `device`, creating it once per GPU.
    public static func shared(for device: MTLDevice) -> MetalRenderContext? {
        let key = device.registryID
        if let existing = sharedByRegistryID.withLock({ $0[key] }) {
            return existing
        }
        guard let created = MetalRenderContext(device: device) else { return nil }
        return sharedByRegistryID.withLock { map in
            if let existing = map[key] {
                return existing
            }
            map[key] = created
            return created
        }
    }

    public init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue() else { return nil }
        queue.label = "AcidScope.SharedMetalQueue"

        let samplerDesc = MTLSamplerDescriptor()
        samplerDesc.minFilter = .linear
        samplerDesc.magFilter = .linear
        samplerDesc.sAddressMode = .clampToEdge
        samplerDesc.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDesc) else { return nil }

        let hudDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        hudDesc.storageMode = .shared
        hudDesc.usage = [.shaderRead]
        guard let fallback = device.makeTexture(descriptor: hudDesc) else { return nil }
        var zero: UInt32 = 0
        fallback.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 4)

        self.device = device
        self.commandQueue = queue
        self.linearSampler = sampler
        self.fallbackHUDTexture = fallback
    }

    // MARK: - Display Render Pipeline

    private static let displayShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    struct DisplayUniforms {
        float2 uvScale;
    };

    vertex VertexOut acidscope_fullscreen_vs(uint vid [[vertex_id]]) {
        // Fullscreen triangle covering NDC [-1, 1] completely (allows loadAction = .dontCare).
        float2 pos = float2((vid == 1) ? 3.0 : -1.0,
                            (vid == 2) ? 3.0 : -1.0);
        // OpenGL FBOs store row 0 at visual bottom and row H-1 at visual top.
        // Metal NDC is Y-up (pos.y = +1 at screen top) while Metal texture V is
        // top-down (uv.y = 0 at row 0, uv.y = 1 at row H-1), so (pos.y + 1.0) * 0.5
        // places OpenGL top (row H-1) at screen top and matches MetalUYVYConverter (NDI).
        float2 uv = float2((pos.x + 1.0) * 0.5,
                           (pos.y + 1.0) * 0.5);
        VertexOut out;
        out.position = float4(pos, 0.0, 1.0);
        out.uv = uv;
        return out;
    }

    fragment float4 acidscope_fullscreen_fs(VertexOut in [[stage_in]],
                                            texture2d<float, access::sample> tex [[texture(0)]],
                                            sampler samp [[sampler(0)]],
                                            constant DisplayUniforms &u [[buffer(0)]]) {
        float2 mapped = (in.uv - 0.5) * u.uvScale + 0.5;
        if (mapped.x < 0.0 || mapped.x > 1.0 || mapped.y < 0.0 || mapped.y > 1.0) {
            return float4(0.0, 0.0, 0.0, 1.0);
        }
        float4 c = tex.sample(samp, mapped);
        return float4(c.rgb, 1.0);
    }
    """

    public func displayPipeline() -> MTLRenderPipelineState? {
        if let cached = cacheBox.withLock({ $0.displayPipeline.map(UncheckedSendable.init) }) {
            return cached.value
        }
        do {
            let library = try device.makeLibrary(source: Self.displayShaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: "acidscope_fullscreen_vs")
            desc.fragmentFunction = library.makeFunction(name: "acidscope_fullscreen_fs")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            let pipeline = try device.makeRenderPipelineState(descriptor: desc)
            let boxed = UncheckedSendable(value: pipeline)
            return cacheBox.withLock { state -> UncheckedSendable<MTLRenderPipelineState> in
                if let existing = state.displayPipeline { return UncheckedSendable(value: existing) }
                state.displayPipeline = boxed.value
                return boxed
            }.value
        } catch {
            print("[MetalRenderContext] Failed to compile display pipeline: \(error)")
            return nil
        }
    }

    // MARK: - Snapshot Downscale Pipeline

    private static let snapshotShaderSource = """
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

    public func snapshotPipeline() -> MTLRenderPipelineState? {
        if let cached = cacheBox.withLock({ $0.snapshotPipeline.map(UncheckedSendable.init) }) {
            return cached.value
        }
        do {
            let library = try device.makeLibrary(source: Self.snapshotShaderSource, options: nil)
            guard let vs = library.makeFunction(name: "snapshotVertex"),
                  let fs = library.makeFunction(name: "snapshotFragment") else {
                return nil
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vs
            desc.fragmentFunction = fs
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            let pipeline = try device.makeRenderPipelineState(descriptor: desc)
            let boxed = UncheckedSendable(value: pipeline)
            return cacheBox.withLock { state -> UncheckedSendable<MTLRenderPipelineState> in
                if let existing = state.snapshotPipeline { return UncheckedSendable(value: existing) }
                state.snapshotPipeline = boxed.value
                return boxed
            }.value
        } catch {
            print("[MetalRenderContext] Failed to compile snapshot pipeline: \(error)")
            return nil
        }
    }

    // MARK: - NDI UYVY / BGRA Compute Pipelines (Function-Constant Specialized)

    private static let converterShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    constant bool kFlipY [[function_constant(0)]];
    constant bool kHudEnabled [[function_constant(1)]];

    struct ConvertUniforms {
        uint outWidth;
        uint outHeight;
        float2 uvScale;
        float4 hudRectUV;
    };

    inline float3 sampleComposite(
        texture2d<float, access::sample> srcTex,
        texture2d<float, access::sample> hudTex,
        sampler samp,
        float u,
        float vOut,
        float2 uvScale,
        float4 hudRectUV
    ) {
        float2 uvMapped = (float2(u, vOut) - 0.5) * uvScale + 0.5;
        float3 rgb;
        if (uvMapped.x < 0.0 || uvMapped.x > 1.0 || uvMapped.y < 0.0 || uvMapped.y > 1.0) {
            rgb = float3(0.0);
        } else {
            float vSrc = kFlipY ? (1.0 - uvMapped.y) : uvMapped.y;
            rgb = srcTex.sample(samp, float2(uvMapped.x, vSrc)).rgb;
        }
        if (kHudEnabled
            && u >= hudRectUV.x && u <= hudRectUV.z
            && vOut >= hudRectUV.y && vOut <= hudRectUV.w) {
            float2 span = max(hudRectUV.zw - hudRectUV.xy, float2(1e-5));
            float2 hudUV = (float2(u, vOut) - hudRectUV.xy) / span;
            // CoreGraphics premultipliedFirst outputs premultiplied RGB: use standard premultiplied over.
            float4 hud = hudTex.sample(samp, hudUV);
            rgb = hud.rgb + rgb * (1.0 - hud.a);
        }
        return clamp(rgb, 0.0, 1.0);
    }

    // Rec.709 Studio Swing: Y in [16, 235], U/V in [16, 240]
    inline float luma709(float3 rgb) {
        return 16.0 + 46.5594 * rgb.r + 156.6288 * rgb.g + 15.8118 * rgb.b;
    }

    inline float2 chroma709(float3 rgb) {
        float u = 128.0 - 25.6641 * rgb.r - 86.3359 * rgb.g + 112.0000 * rgb.b;
        float v = 128.0 + 112.0000 * rgb.r - 101.7302 * rgb.g - 10.2698 * rgb.b;
        return float2(u, v);
    }

    kernel void acidscope_bgra_to_uyvy(
        texture2d<float, access::sample> srcTex [[texture(0)]],
        texture2d<float, access::sample> hudTex [[texture(1)]],
        device uchar4 *dst [[buffer(0)]],
        constant ConvertUniforms &u [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint pairWidth = u.outWidth >> 1;
        if (gid.x >= pairWidth || gid.y >= u.outHeight) {
            return;
        }

        constexpr sampler linearSamp(coord::normalized, address::clamp_to_edge, filter::linear);
        float invW = 1.0 / float(u.outWidth);
        float vOut = (float(gid.y) + 0.5) / float(u.outHeight);
        float u0 = (float(gid.x * 2) + 0.5) * invW;
        float u1 = (float(gid.x * 2 + 1) + 0.5) * invW;

        float3 rgb0 = sampleComposite(srcTex, hudTex, linearSamp, u0, vOut, u.uvScale, u.hudRectUV);
        float3 rgb1 = sampleComposite(srcTex, hudTex, linearSamp, u1, vOut, u.uvScale, u.hudRectUV);

        float y0 = clamp(rint(luma709(rgb0)), 16.0, 235.0);
        float y1 = clamp(rint(luma709(rgb1)), 16.0, 235.0);
        float2 uv = clamp(rint(chroma709(0.5 * (rgb0 + rgb1))), 16.0, 240.0);

        uint dstIndex = gid.y * pairWidth + gid.x;
        dst[dstIndex] = uchar4(uchar(uv.x), uchar(y0), uchar(uv.y), uchar(y1));
    }

    kernel void acidscope_bgra_yflip(
        texture2d<float, access::sample> srcTex [[texture(0)]],
        texture2d<float, access::sample> hudTex [[texture(1)]],
        device uchar4 *dst [[buffer(0)]],
        constant ConvertUniforms &u [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= u.outWidth || gid.y >= u.outHeight) {
            return;
        }

        constexpr sampler linearSamp(coord::normalized, address::clamp_to_edge, filter::linear);
        float uCoord = (float(gid.x) + 0.5) / float(u.outWidth);
        float vOut = (float(gid.y) + 0.5) / float(u.outHeight);

        float3 rgb = sampleComposite(srcTex, hudTex, linearSamp, uCoord, vOut, u.uvScale, u.hudRectUV);
        uchar r = uchar(clamp(rint(rgb.r * 255.0), 0.0, 255.0));
        uchar g = uchar(clamp(rint(rgb.g * 255.0), 0.0, 255.0));
        uchar b = uchar(clamp(rint(rgb.b * 255.0), 0.0, 255.0));

        uint dstIndex = gid.y * u.outWidth + gid.x;
        dst[dstIndex] = uchar4(b, g, r, 255);
    }
    """

    public func converterPipeline(for key: ConverterVariantKey) throws -> MTLComputePipelineState {
        if let cached = cacheBox.withLock({ $0.converterPipelines[key].map(UncheckedSendable.init) }) {
            return cached.value
        }

        let library: MTLLibrary
        if let existing = cacheBox.withLock({ $0.converterLibrary.map(UncheckedSendable.init) }) {
            library = existing.value
        } else {
            let compiled = UncheckedSendable(value: try device.makeLibrary(source: Self.converterShaderSource, options: nil))
            library = cacheBox.withLock { state -> UncheckedSendable<MTLLibrary> in
                if let existing = state.converterLibrary { return UncheckedSendable(value: existing) }
                state.converterLibrary = compiled.value
                return compiled
            }.value
        }

        let constants = MTLFunctionConstantValues()
        var flipY = key.flipY
        var hudEnabled = key.hudEnabled
        constants.setConstantValue(&flipY, type: .bool, index: 0)
        constants.setConstantValue(&hudEnabled, type: .bool, index: 1)

        let fnName = key.isBGRA ? "acidscope_bgra_yflip" : "acidscope_bgra_to_uyvy"
        let fn = try library.makeFunction(name: fnName, constantValues: constants)
        let pipeline = UncheckedSendable(value: try device.makeComputePipelineState(function: fn))

        return cacheBox.withLock { state -> UncheckedSendable<MTLComputePipelineState> in
            if let existing = state.converterPipelines[key] { return UncheckedSendable(value: existing) }
            state.converterPipelines[key] = pipeline.value
            return pipeline
        }.value
    }

    public func emptyHUDTexture() -> MTLTexture? {
        fallbackHUDTexture
    }
}
