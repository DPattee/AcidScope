import AppKit

/// Builds a cached static template `NSImage` for the macOS `MenuBarExtra` label so SwiftUI's
/// `.menu`-style status item receives a pure `Image` showing only the AcidScope waveform.
@MainActor
public enum MenuBarStatusIcon {
    private static var cache: [Int: NSImage] = [:]

    private static let width: CGFloat = 22.0
    private static let height: CGFloat = 18.0
    private static let horizontalPadding: CGFloat = 1.5
    private static let accessibilityLabel = "AcidScope"
    private static let maxCacheEntries = 16

    public static func image(scale: CGFloat = 2.0) -> NSImage {
        let effectiveScale = max(2.0, scale.rounded())
        let cacheKey = Int(effectiveScale)
        if let cached = cache[cacheKey] {
            return cached
        }

        let size = NSSize(width: width, height: height)
        let pixelWidth = Int(width * effectiveScale)
        let pixelHeight = Int(height * effectiveScale)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return emptyTemplateImage(size: size)
        }

        rep.size = size

        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return emptyTemplateImage(size: size)
        }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high

        let cgContext = ctx.cgContext
        cgContext.clear(CGRect(origin: .zero, size: size))
        cgContext.setAllowsAntialiasing(true)
        cgContext.setShouldAntialias(true)

        let waveformPath = makeWaveformPath(
            minX: horizontalPadding + 0.5,
            maxX: width - horizontalPadding - 0.5,
            baseY: height / 2.0 - 0.55,
            amplitude: 6.2
        )

        cgContext.saveGState()
        cgContext.setBlendMode(.normal)
        cgContext.setStrokeColor(CGColor(gray: 0.0, alpha: 1.0))
        cgContext.setLineWidth(1.5)
        cgContext.setLineCap(.round)
        cgContext.setLineJoin(.round)
        cgContext.addPath(waveformPath)
        cgContext.strokePath()
        cgContext.restoreGState()

        let image = NSImage(size: size)
        image.addRepresentation(rep)
        image.isTemplate = true
        image.accessibilityDescription = accessibilityLabel

        if cache.count > maxCacheEntries {
            cache.removeAll(keepingCapacity: true)
        }
        cache[cacheKey] = image
        return image
    }

    private static func emptyTemplateImage(size: NSSize) -> NSImage {
        let fallback = NSImage(size: size)
        fallback.isTemplate = true
        fallback.accessibilityDescription = accessibilityLabel
        return fallback
    }

    private static func makeWaveformPath(
        minX: CGFloat,
        maxX: CGFloat,
        baseY: CGFloat,
        amplitude: CGFloat
    ) -> CGPath {
        let steps = 72
        let span = maxX - minX
        let omega = 4.8 * Double.pi
        let sigma = 0.48
        let path = CGMutablePath()

        for step in 0...steps {
            let fraction = Double(step) / Double(steps)
            let u = fraction * 2.0 - 1.0 // [-1, 1]
            let edgeTaper = max(0.0, 1.0 - pow(abs(u), 4.0))
            let envelope = exp(-pow(u / sigma, 2.0))
            let yOffset = Double(amplitude) * cos(omega * u) * envelope * edgeTaper
            let point = CGPoint(x: minX + span * CGFloat(fraction), y: baseY + CGFloat(yOffset))

            if step == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }

        return path
    }
}
