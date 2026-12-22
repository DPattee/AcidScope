import AcidScopeProtocol
import CoreGraphics
import CoreText
import Foundation
import Metal
import simd
import Synchronization

public struct NDIHUDBurnInState: Equatable, Sendable {
    public let title: String
    public let author: String
    public let audioSourceName: String
    public let playlistName: String?
    public let scanlinesEnabled: Bool
    public let isLocked: Bool
    public let isMuted: Bool
    public let isVisible: Bool

    public init(
        title: String,
        author: String,
        audioSourceName: String,
        playlistName: String? = nil,
        scanlinesEnabled: Bool = false,
        isLocked: Bool,
        isMuted: Bool,
        isVisible: Bool
    ) {
        self.title = title
        self.author = author
        self.audioSourceName = audioSourceName
        self.playlistName = playlistName
        self.scanlinesEnabled = scanlinesEnabled
        self.isLocked = isLocked
        self.isMuted = isMuted
        self.isVisible = isVisible
    }
}

public enum MetalUYVYConverterError: Error, Sendable {
    case failedToCompileShaders(String)
    case invalidDimensions
}

/// GPU compute converter transforming `IOSurface`-backed BGRA8 textures into packed Rec.709
/// Studio Swing UYVY 4:2:2 (or Y-flipped BGRA 4:4:4) with aspect-ratio scaling, optional Y-flip,
/// and premultiplied compact-strip retro HUD burn-in.
public final class MetalUYVYConverter: @unchecked Sendable {
    private struct Uniforms {
        var outWidth: UInt32
        var outHeight: UInt32
        var flipY: UInt32
        var hudEnabled: UInt32
        var uvScale: SIMD2<Float>
        var pad: SIMD2<Float> = .zero
        var hudRectUV: SIMD4<Float>
    }

    public let device: MTLDevice
    private let uyvyPipeline: MTLComputePipelineState
    private let bgraPipeline: MTLComputePipelineState
    private let hudBuilder: NDIHUDBurnInTextureBuilder
    private let emptyHUDTexture: MTLTexture

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct ConvertUniforms {
        uint outWidth;
        uint outHeight;
        uint flipY;
        uint hudEnabled;
        float2 uvScale;
        float2 _pad;
        float4 hudRectUV;
    };

    inline float3 sampleComposite(
        texture2d<float, access::sample> srcTex,
        texture2d<float, access::sample> hudTex,
        sampler samp,
        float u,
        float vOut,
        bool flipY,
        bool hudEnabled,
        float2 uvScale,
        float4 hudRectUV
    ) {
        float2 uvMapped = (float2(u, vOut) - 0.5) * uvScale + 0.5;
        float3 rgb;
        if (uvMapped.x < 0.0 || uvMapped.x > 1.0 || uvMapped.y < 0.0 || uvMapped.y > 1.0) {
            rgb = float3(0.0);
        } else {
            float vSrc = flipY ? (1.0 - uvMapped.y) : uvMapped.y;
            rgb = srcTex.sample(samp, float2(uvMapped.x, vSrc)).rgb;
        }
        if (hudEnabled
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

        bool doFlip = (u.flipY != 0);
        bool doHUD = (u.hudEnabled != 0);

        float3 rgb0 = sampleComposite(srcTex, hudTex, linearSamp, u0, vOut, doFlip, doHUD, u.uvScale, u.hudRectUV);
        float3 rgb1 = sampleComposite(srcTex, hudTex, linearSamp, u1, vOut, doFlip, doHUD, u.uvScale, u.hudRectUV);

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

        float3 rgb = sampleComposite(srcTex, hudTex, linearSamp, uCoord, vOut, u.flipY != 0, u.hudEnabled != 0, u.uvScale, u.hudRectUV);
        uchar r = uchar(clamp(rint(rgb.r * 255.0), 0.0, 255.0));
        uchar g = uchar(clamp(rint(rgb.g * 255.0), 0.0, 255.0));
        uchar b = uchar(clamp(rint(rgb.b * 255.0), 0.0, 255.0));

        uint dstIndex = gid.y * u.outWidth + gid.x;
        dst[dstIndex] = uchar4(b, g, r, 255);
    }
    """

    public init(device: MTLDevice) throws {
        self.device = device
        self.hudBuilder = NDIHUDBurnInTextureBuilder(device: device)

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            guard let uyvyFn = library.makeFunction(name: "acidscope_bgra_to_uyvy"),
                  let bgraFn = library.makeFunction(name: "acidscope_bgra_yflip") else {
                throw MetalUYVYConverterError.failedToCompileShaders("Missing compute kernel functions")
            }
            self.uyvyPipeline = try device.makeComputePipelineState(function: uyvyFn)
            self.bgraPipeline = try device.makeComputePipelineState(function: bgraFn)
        } catch let error as MetalUYVYConverterError {
            throw error
        } catch {
            throw MetalUYVYConverterError.failedToCompileShaders(String(describing: error))
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let fallback = device.makeTexture(descriptor: desc) else {
            throw MetalUYVYConverterError.failedToCompileShaders("Failed to allocate fallback HUD texture")
        }
        var zero: UInt32 = 0
        fallback.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 4)
        self.emptyHUDTexture = fallback
    }

    public static func computeUVScale(
        sourceWidth: Int,
        sourceHeight: Int,
        outWidth: Int,
        outHeight: Int,
        scalingMode: AspectScalingMode
    ) -> SIMD2<Float> {
        guard sourceWidth > 0, sourceHeight > 0, outWidth > 0, outHeight > 0 else {
            return SIMD2<Float>(1, 1)
        }
        let srcAspect = Float(sourceWidth) / Float(sourceHeight)
        let dstAspect = Float(outWidth) / Float(outHeight)
        guard abs(srcAspect - dstAspect) > 1e-4 else {
            return SIMD2<Float>(1, 1)
        }
        switch scalingMode {
        case .stretch:
            return SIMD2<Float>(1, 1)
        case .aspectFill:
            if dstAspect > srcAspect {
                return SIMD2<Float>(1, srcAspect / dstAspect)
            } else {
                return SIMD2<Float>(dstAspect / srcAspect, 1)
            }
        case .aspectFit:
            if dstAspect > srcAspect {
                return SIMD2<Float>(dstAspect / srcAspect, 1)
            } else {
                return SIMD2<Float>(1, srcAspect / dstAspect)
            }
        }
    }

    public func encodeUYVY(
        commandBuffer: MTLCommandBuffer,
        source: MTLTexture,
        destination: MTLBuffer,
        outWidth: Int,
        outHeight: Int,
        flipY: Bool = true,
        scalingMode: AspectScalingMode = .aspectFill,
        hudState: NDIHUDBurnInState? = nil
    ) -> Bool {
        let alignedWidth = outWidth & ~1
        guard alignedWidth >= 2, outHeight >= 2 else { return false }
        let requiredBytes = alignedWidth * outHeight * 2
        guard destination.length >= requiredBytes else { return false }

        let hudStrip: NDIHUDBurnInTextureBuilder.StripResult?
        if let hudState, hudState.isVisible {
            hudStrip = hudBuilder.strip(for: hudState, frameWidth: alignedWidth, frameHeight: outHeight)
        } else {
            hudStrip = nil
        }

        let uvScale = Self.computeUVScale(
            sourceWidth: source.width,
            sourceHeight: source.height,
            outWidth: alignedWidth,
            outHeight: outHeight,
            scalingMode: scalingMode
        )

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        var uniforms = Uniforms(
            outWidth: UInt32(alignedWidth),
            outHeight: UInt32(outHeight),
            flipY: flipY ? 1 : 0,
            hudEnabled: (hudStrip != nil) ? 1 : 0,
            uvScale: uvScale,
            hudRectUV: hudStrip?.rectUV ?? .zero
        )

        encoder.setComputePipelineState(uyvyPipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(hudStrip?.texture ?? emptyHUDTexture, index: 1)
        encoder.setBuffer(destination, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 1)

        let pairWidth = alignedWidth / 2
        let grid = MTLSize(width: pairWidth, height: outHeight, depth: 1)
        let tgW = min(16, max(1, uyvyPipeline.threadExecutionWidth))
        let tgH = min(16, max(1, uyvyPipeline.maxTotalThreadsPerThreadgroup / tgW))
        let threadgroup = MTLSize(width: tgW, height: tgH, depth: 1)
        encoder.dispatchThreads(grid, threadsPerThreadgroup: threadgroup)
        encoder.endEncoding()
        return true
    }

    public func encodeBGRA(
        commandBuffer: MTLCommandBuffer,
        source: MTLTexture,
        destination: MTLBuffer,
        outWidth: Int,
        outHeight: Int,
        flipY: Bool = true,
        scalingMode: AspectScalingMode = .aspectFill,
        hudState: NDIHUDBurnInState? = nil
    ) -> Bool {
        guard outWidth >= 2, outHeight >= 2 else { return false }
        let requiredBytes = outWidth * outHeight * 4
        guard destination.length >= requiredBytes else { return false }

        let hudStrip: NDIHUDBurnInTextureBuilder.StripResult?
        if let hudState, hudState.isVisible {
            hudStrip = hudBuilder.strip(for: hudState, frameWidth: outWidth, frameHeight: outHeight)
        } else {
            hudStrip = nil
        }

        let uvScale = Self.computeUVScale(
            sourceWidth: source.width,
            sourceHeight: source.height,
            outWidth: outWidth,
            outHeight: outHeight,
            scalingMode: scalingMode
        )

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        var uniforms = Uniforms(
            outWidth: UInt32(outWidth),
            outHeight: UInt32(outHeight),
            flipY: flipY ? 1 : 0,
            hudEnabled: (hudStrip != nil) ? 1 : 0,
            uvScale: uvScale,
            hudRectUV: hudStrip?.rectUV ?? .zero
        )

        encoder.setComputePipelineState(bgraPipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(hudStrip?.texture ?? emptyHUDTexture, index: 1)
        encoder.setBuffer(destination, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 1)

        let grid = MTLSize(width: outWidth, height: outHeight, depth: 1)
        let tgW = min(16, max(1, bgraPipeline.threadExecutionWidth))
        let tgH = min(16, max(1, bgraPipeline.maxTotalThreadsPerThreadgroup / tgW))
        let threadgroup = MTLSize(width: tgW, height: tgH, depth: 1)
        encoder.dispatchThreads(grid, threadsPerThreadgroup: threadgroup)
        encoder.endEncoding()
        return true
    }
}

/// Rasterizes the retro HUD overlay into a compact strip BGRA8 `MTLTexture`,
/// cached under a `Mutex` and rebuilt only when content or frame dimensions change.
final class NDIHUDBurnInTextureBuilder: @unchecked Sendable {
    struct StripResult: @unchecked Sendable {
        let texture: MTLTexture
        let rectUV: SIMD4<Float>
    }

    private struct CacheState: @unchecked Sendable {
        var state: NDIHUDBurnInState?
        var frameWidth: Int = 0
        var frameHeight: Int = 0
        var result: StripResult?
    }

    private let device: MTLDevice
    private let cacheBox = Mutex<CacheState>(CacheState())

    init(device: MTLDevice) {
        self.device = device
    }

    func strip(for state: NDIHUDBurnInState, frameWidth: Int, frameHeight: Int) -> StripResult? {
        guard frameWidth >= 64, frameHeight >= 64, state.isVisible else { return nil }

        if let hit = cacheBox.withLock({ cache -> StripResult? in
            if cache.state == state, cache.frameWidth == frameWidth, cache.frameHeight == frameHeight {
                return cache.result
            }
            return nil
        }) {
            return hit
        }

        let scale = max(0.5, min(2.0, CGFloat(frameHeight) / 1080.0))
        let margin = max(4.0, (28.0 * scale).rounded())
        let padX = 20.0 * scale
        let padY = 14.0 * scale
        let barH = max(24, min(frameHeight - Int(margin * 2), Int((74.0 * scale).rounded())))
        let barW = max(32, min(frameWidth - Int(margin * 2), Int((960.0 * scale).rounded())))
        let barX = Int(margin)
        let barY = max(0, frameHeight - Int(margin) - barH)

        let bytesPerRow = barW * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * barH)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        let rendered: Bool = pixels.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: barW,
                      height: barH,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }

            // Flip CG context to top-down coordinates matching the NDI output frame.
            ctx.translateBy(x: 0, y: CGFloat(barH))
            ctx.scaleBy(x: 1, y: -1)
            ctx.clear(CGRect(x: 0, y: 0, width: barW, height: barH))

            let barRect = CGRect(x: 0, y: 0, width: barW, height: barH)
            let cornerRadius = min(10.0 * scale, CGFloat(barH) * 0.25)
            let path = CGPath(roundedRect: barRect.insetBy(dx: 0.75, dy: 0.75), cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setFillColor(red: 0.04, green: 0.06, blue: 0.08, alpha: 0.78)
            ctx.fillPath()

            if state.scanlinesEnabled {
                ctx.addPath(path)
                ctx.clip()
                ctx.setFillColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.16)
                var y = 0
                while y < barH {
                    ctx.fill(CGRect(x: 0, y: y, width: barW, height: 1))
                    y += 2
                }
            }
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(path)
            ctx.setStrokeColor(red: 0.0, green: 0.90, blue: 0.65, alpha: 0.75)
            ctx.setLineWidth(max(1.0, 1.5 * scale))
            ctx.strokePath()
            ctx.restoreGState()

            let titleFont = CTFontCreateWithName("Menlo-Bold" as CFString, 22.0 * scale, nil)
            let subFont = CTFontCreateWithName("Menlo-Regular" as CFString, 14.0 * scale, nil)

            let titleColor = CGColor(red: 0.0, green: 0.96, blue: 0.72, alpha: 1.0)
            let subColor = CGColor(red: 0.85, green: 0.92, blue: 0.94, alpha: 0.92)

            var subtitleParts = [state.author.isEmpty ? "Unknown" : state.author]
            if let playlist = state.playlistName, !playlist.isEmpty {
                subtitleParts.append(playlist)
            }
            subtitleParts.append(state.audioSourceName)
            if state.isLocked { subtitleParts.append("[LOCK]") }
            if state.isMuted { subtitleParts.append("[MUTE]") }
            let subtitle = subtitleParts.joined(separator: "  ·  ")

            ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
            drawLine(
                in: ctx,
                text: state.title,
                font: titleFont,
                color: titleColor,
                origin: CGPoint(x: padX, y: padY + 20.0 * scale)
            )
            drawLine(
                in: ctx,
                text: subtitle,
                font: subFont,
                color: subColor,
                origin: CGPoint(x: padX, y: padY + 46.0 * scale)
            )
            return true
        }

        guard rendered else { return nil }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: barW,
            height: barH,
            mipmapped: false
        )
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        pixels.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake2D(0, 0, barW, barH),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: bytesPerRow
            )
        }

        let invW = 1.0 / Float(frameWidth)
        let invH = 1.0 / Float(frameHeight)
        let rectUV = SIMD4<Float>(
            Float(barX) * invW,
            Float(barY) * invH,
            Float(barX + barW) * invW,
            Float(barY + barH) * invH
        )
        let result = StripResult(texture: texture, rectUV: rectUV)
        cacheBox.withLock { cache in
            cache.state = state
            cache.frameWidth = frameWidth
            cache.frameHeight = frameHeight
            cache.result = result
        }
        return result
    }

    private func drawLine(in ctx: CGContext, text: String, font: CTFont, color: CGColor, origin: CGPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let attributed = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attributed)
        ctx.textPosition = origin
        CTLineDraw(line, ctx)
    }
}
