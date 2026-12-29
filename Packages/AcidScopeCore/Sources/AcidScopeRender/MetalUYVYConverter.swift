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
    public let isLocked: Bool
    public let isMuted: Bool
    public let isVisible: Bool

    public init(
        title: String,
        author: String,
        audioSourceName: String,
        playlistName: String? = nil,
        isLocked: Bool,
        isMuted: Bool,
        isVisible: Bool
    ) {
        self.title = title
        self.author = author
        self.audioSourceName = audioSourceName
        self.playlistName = playlistName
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
/// Studio Swing UYVY 4:2:2 (or Y-flipped BGRA 4:4:4) with aspect-ratio scaling, function-constant-
/// specialized Y-flip & HUD burn-in (zero per-pixel branching when HUD is off), and Apple Silicon
/// `32x8` SIMD-width-aligned threadgroup dispatch.
public final class MetalUYVYConverter: @unchecked Sendable {
    private struct Uniforms {
        var outWidth: UInt32
        var outHeight: UInt32
        var uvScale: SIMD2<Float>
        var hudRectUV: SIMD4<Float>
    }

    public let device: MTLDevice
    private let renderContext: MetalRenderContext
    private let hudBuilder: NDIHUDBurnInTextureBuilder
    private let emptyHUDTexture: MTLTexture

    public init(device: MTLDevice) throws {
        self.device = device
        guard let ctx = MetalRenderContext.shared(for: device),
              let fallback = ctx.emptyHUDTexture() else {
            throw MetalUYVYConverterError.failedToCompileShaders("Failed to initialize MetalRenderContext")
        }
        self.renderContext = ctx
        self.emptyHUDTexture = fallback
        self.hudBuilder = NDIHUDBurnInTextureBuilder(device: device)

        // Pre-warm the most common pipelines (flipY=true, hudEnabled=false) on init so first frame has zero compile hitch.
        do {
            _ = try ctx.converterPipeline(for: .init(isBGRA: false, flipY: true, hudEnabled: false))
            _ = try ctx.converterPipeline(for: .init(isBGRA: true, flipY: true, hudEnabled: false))
        } catch {
            throw MetalUYVYConverterError.failedToCompileShaders(String(describing: error))
        }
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

        let variant = MetalRenderContext.ConverterVariantKey(
            isBGRA: false,
            flipY: flipY,
            hudEnabled: hudStrip != nil
        )
        guard let pipeline = try? renderContext.converterPipeline(for: variant),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return false
        }

        let uvScale = Self.computeUVScale(
            sourceWidth: source.width,
            sourceHeight: source.height,
            outWidth: alignedWidth,
            outHeight: outHeight,
            scalingMode: scalingMode
        )

        var uniforms = Uniforms(
            outWidth: UInt32(alignedWidth),
            outHeight: UInt32(outHeight),
            uvScale: uvScale,
            hudRectUV: hudStrip?.rectUV ?? .zero
        )

        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(hudStrip?.texture ?? emptyHUDTexture, index: 1)
        encoder.setBuffer(destination, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 1)

        let pairWidth = alignedWidth / 2
        let grid = MTLSize(width: pairWidth, height: outHeight, depth: 1)
        // Align horizontal threadgroup width to Apple Silicon SIMD width (32) for coalesced linear buffer writes.
        let tgW = min(32, max(1, pipeline.threadExecutionWidth))
        let tgH = min(8, max(1, pipeline.maxTotalThreadsPerThreadgroup / tgW))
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

        let variant = MetalRenderContext.ConverterVariantKey(
            isBGRA: true,
            flipY: flipY,
            hudEnabled: hudStrip != nil
        )
        guard let pipeline = try? renderContext.converterPipeline(for: variant),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return false
        }

        let uvScale = Self.computeUVScale(
            sourceWidth: source.width,
            sourceHeight: source.height,
            outWidth: outWidth,
            outHeight: outHeight,
            scalingMode: scalingMode
        )

        var uniforms = Uniforms(
            outWidth: UInt32(outWidth),
            outHeight: UInt32(outHeight),
            uvScale: uvScale,
            hudRectUV: hudStrip?.rectUV ?? .zero
        )

        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(hudStrip?.texture ?? emptyHUDTexture, index: 1)
        encoder.setBuffer(destination, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 1)

        let grid = MTLSize(width: outWidth, height: outHeight, depth: 1)
        let tgW = min(32, max(1, pipeline.threadExecutionWidth))
        let tgH = min(8, max(1, pipeline.maxTotalThreadsPerThreadgroup / tgW))
        let threadgroup = MTLSize(width: tgW, height: tgH, depth: 1)
        encoder.dispatchThreads(grid, threadsPerThreadgroup: threadgroup)
        encoder.endEncoding()
        return true
    }
}

/// Rasterizes the retro HUD overlay into a compact strip BGRA8 `MTLTexture`,
/// reusing both the scratch pixel buffer and `MTLTexture` when dimensions match
/// and rebuilding pixels only when content or frame dimensions change.
final class NDIHUDBurnInTextureBuilder: @unchecked Sendable {
    struct StripResult: @unchecked Sendable {
        let texture: MTLTexture
        let rectUV: SIMD4<Float>
    }

    private struct CacheState: @unchecked Sendable {
        var state: NDIHUDBurnInState?
        var frameWidth: Int = 0
        var frameHeight: Int = 0
        var barWidth: Int = 0
        var barHeight: Int = 0
        var scratchPixels: [UInt8] = []
        var reusableTexture: MTLTexture?
        var result: StripResult?
    }

    private let device: MTLDevice
    private let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private let cacheBox = Mutex<CacheState>(CacheState())

    init(device: MTLDevice) {
        self.device = device
    }

    func strip(for state: NDIHUDBurnInState, frameWidth: Int, frameHeight: Int) -> StripResult? {
        guard frameWidth >= 64, frameHeight >= 64, state.isVisible else { return nil }

        return cacheBox.withLock { cache -> StripResult? in
            if cache.state == state,
               cache.frameWidth == frameWidth,
               cache.frameHeight == frameHeight,
               let cached = cache.result {
                return cached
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
            let requiredBytes = bytesPerRow * barH
            if cache.scratchPixels.count != requiredBytes {
                cache.scratchPixels = [UInt8](repeating: 0, count: requiredBytes)
            }

            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            let colorSpace = srgbColorSpace

            let rendered: Bool = cache.scratchPixels.withUnsafeMutableBytes { rawBuf in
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

            let texture: MTLTexture
            if let existing = cache.reusableTexture,
               cache.barWidth == barW,
               cache.barHeight == barH {
                texture = existing
            } else {
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm,
                    width: barW,
                    height: barH,
                    mipmapped: false
                )
                desc.storageMode = .shared
                desc.usage = [.shaderRead]
                guard let created = device.makeTexture(descriptor: desc) else { return nil }
                cache.reusableTexture = created
                cache.barWidth = barW
                cache.barHeight = barH
                texture = created
            }

            cache.scratchPixels.withUnsafeBytes { rawBuf in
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
            cache.state = state
            cache.frameWidth = frameWidth
            cache.frameHeight = frameHeight
            cache.result = result
            return result
        }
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
