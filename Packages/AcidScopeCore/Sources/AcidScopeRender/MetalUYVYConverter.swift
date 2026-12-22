import CoreGraphics
import CoreText
import Foundation
import Metal

public struct NDIHUDBurnInState: Equatable, Sendable {
    public let title: String
    public let author: String
    public let audioSourceName: String
    public let isLocked: Bool
    public let isMuted: Bool
    public let isVisible: Bool

    public init(
        title: String,
        author: String,
        audioSourceName: String,
        isLocked: Bool,
        isMuted: Bool,
        isVisible: Bool
    ) {
        self.title = title
        self.author = author
        self.audioSourceName = audioSourceName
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
/// Studio Swing UYVY 4:2:2 (or Y-flipped BGRA 4:4:4) with optional vertical Y-flip and retro HUD burn-in.
public final class MetalUYVYConverter: @unchecked Sendable {
    private struct Uniforms {
        var outWidth: UInt32
        var outHeight: UInt32
        var flipY: UInt32
        var hudEnabled: UInt32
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
    };

    inline float3 sampleComposite(
        texture2d<float, access::sample> srcTex,
        texture2d<float, access::sample> hudTex,
        sampler samp,
        float u,
        float vOut,
        bool flipY,
        bool hudEnabled
    ) {
        float vSrc = flipY ? (1.0 - vOut) : vOut;
        float3 rgb = srcTex.sample(samp, float2(u, vSrc)).rgb;
        if (hudEnabled) {
            float4 hud = hudTex.sample(samp, float2(u, vOut));
            rgb = mix(rgb, hud.rgb, hud.a);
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

        float3 rgb0 = sampleComposite(srcTex, hudTex, linearSamp, u0, vOut, doFlip, doHUD);
        float3 rgb1 = sampleComposite(srcTex, hudTex, linearSamp, u1, vOut, doFlip, doHUD);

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

        float3 rgb = sampleComposite(srcTex, hudTex, linearSamp, uCoord, vOut, u.flipY != 0, u.hudEnabled != 0);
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

    public func encodeUYVY(
        commandBuffer: MTLCommandBuffer,
        source: MTLTexture,
        destination: MTLBuffer,
        outWidth: Int,
        outHeight: Int,
        flipY: Bool = true,
        hudState: NDIHUDBurnInState? = nil
    ) -> Bool {
        let alignedWidth = outWidth & ~1
        guard alignedWidth >= 2, outHeight >= 2 else { return false }
        let requiredBytes = alignedWidth * outHeight * 2
        guard destination.length >= requiredBytes else { return false }

        let hudTexture: MTLTexture?
        if let hudState, hudState.isVisible {
            hudTexture = hudBuilder.texture(for: hudState, width: alignedWidth, height: outHeight)
        } else {
            hudTexture = nil
        }

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        var uniforms = Uniforms(
            outWidth: UInt32(alignedWidth),
            outHeight: UInt32(outHeight),
            flipY: flipY ? 1 : 0,
            hudEnabled: (hudTexture != nil) ? 1 : 0
        )

        encoder.setComputePipelineState(uyvyPipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(hudTexture ?? emptyHUDTexture, index: 1)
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
        hudState: NDIHUDBurnInState? = nil
    ) -> Bool {
        guard outWidth >= 2, outHeight >= 2 else { return false }
        let requiredBytes = outWidth * outHeight * 4
        guard destination.length >= requiredBytes else { return false }

        let hudTexture: MTLTexture?
        if let hudState, hudState.isVisible {
            hudTexture = hudBuilder.texture(for: hudState, width: outWidth, height: outHeight)
        } else {
            hudTexture = nil
        }

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        var uniforms = Uniforms(
            outWidth: UInt32(outWidth),
            outHeight: UInt32(outHeight),
            flipY: flipY ? 1 : 0,
            hudEnabled: (hudTexture != nil) ? 1 : 0
        )

        encoder.setComputePipelineState(bgraPipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(hudTexture ?? emptyHUDTexture, index: 1)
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

/// Rasterizes the retro HUD overlay into a cached BGRA8 `MTLTexture` only when content or dimensions change.
final class NDIHUDBurnInTextureBuilder: @unchecked Sendable {
    private let device: MTLDevice
    private var cachedState: NDIHUDBurnInState?
    private var cachedWidth: Int = 0
    private var cachedHeight: Int = 0
    private var cachedTexture: MTLTexture?

    init(device: MTLDevice) {
        self.device = device
    }

    func texture(for state: NDIHUDBurnInState, width: Int, height: Int) -> MTLTexture? {
        guard width >= 64, height >= 64, state.isVisible else { return nil }
        if cachedState == state, cachedWidth == width, cachedHeight == height, let cachedTexture {
            return cachedTexture
        }

        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        let rendered: Bool = pixels.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }

            // Flip CG context to top-down coordinates matching the NDI output frame.
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))

            let scale = max(0.5, min(2.0, CGFloat(height) / 1080.0))
            let margin = 28.0 * scale
            let padX = 20.0 * scale
            let padY = 14.0 * scale
            let barH = 74.0 * scale
            let barW = min(CGFloat(width) - margin * 2.0, 960.0 * scale)
            let barRect = CGRect(
                x: margin,
                y: CGFloat(height) - margin - barH,
                width: barW,
                height: barH
            )

            let path = CGPath(roundedRect: barRect, cornerWidth: 10.0 * scale, cornerHeight: 10.0 * scale, transform: nil)
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setFillColor(red: 0.04, green: 0.06, blue: 0.08, alpha: 0.78)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(red: 0.0, green: 0.90, blue: 0.65, alpha: 0.75)
            ctx.setLineWidth(max(1.0, 1.5 * scale))
            ctx.strokePath()
            ctx.restoreGState()

            let titleFont = CTFontCreateWithName("Menlo-Bold" as CFString, 22.0 * scale, nil)
            let subFont = CTFontCreateWithName("Menlo-Regular" as CFString, 14.0 * scale, nil)

            let titleColor = CGColor(red: 0.0, green: 0.96, blue: 0.72, alpha: 1.0)
            let subColor = CGColor(red: 0.85, green: 0.92, blue: 0.94, alpha: 0.92)

            var subtitleParts = [state.author.isEmpty ? "Unknown" : state.author, state.audioSourceName]
            if state.isLocked { subtitleParts.append("[LOCK]") }
            if state.isMuted { subtitleParts.append("[MUTE]") }
            let subtitle = subtitleParts.joined(separator: "  ·  ")

            ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
            drawLine(
                in: ctx,
                text: state.title,
                font: titleFont,
                color: titleColor,
                origin: CGPoint(x: barRect.minX + padX, y: barRect.minY + padY + 20.0 * scale)
            )
            drawLine(
                in: ctx,
                text: subtitle,
                font: subFont,
                color: subColor,
                origin: CGPoint(x: barRect.minX + padX, y: barRect.minY + padY + 46.0 * scale)
            )
            return true
        }

        guard rendered else { return nil }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        pixels.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: bytesPerRow
            )
        }

        cachedState = state
        cachedWidth = width
        cachedHeight = height
        cachedTexture = texture
        return texture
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
