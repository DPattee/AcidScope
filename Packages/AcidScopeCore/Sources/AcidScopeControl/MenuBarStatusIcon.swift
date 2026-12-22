import AcidScopeProtocol
import AppKit

/// Builds cached template `NSImage` assets for the macOS `MenuBarExtra` label so SwiftUI's
/// `.menu`-style status item receives a pure `Image` instead of a custom `HStack` view.
@MainActor
public enum MenuBarStatusIcon {
    public struct Spec: Equatable, Hashable, Sendable {
        public let symbolName: String
        public let badgeCount: Int?
        public let accessibilityDescription: String

        public init(symbolName: String, badgeCount: Int?, accessibilityDescription: String) {
            self.symbolName = symbolName
            self.badgeCount = badgeCount
            self.accessibilityDescription = accessibilityDescription
        }
    }

    private struct CacheKey: Hashable {
        let spec: Spec
        let scaleInt: Int
    }

    private static var cache: [CacheKey: NSImage] = [:]

    private static let height: CGFloat = 18.0
    private static let horizontalPadding: CGFloat = 2.0
    private static let badgeSpacing: CGFloat = 3.0
    private static let maxCacheEntries = 64

    public static func spec(isVisualizerOpen: Bool, ndiVideo: NDIVideoState) -> Spec {
        let isNDIStreamingActive = ndiVideo.enabled && (!ndiVideo.pauseWhenNoReceivers || ndiVideo.receiverCount > 0)

        let symbolName: String
        if isNDIStreamingActive {
            symbolName = "dot.radiowaves.left.and.right"
        } else if ndiVideo.enabled {
            symbolName = "dot.radiowaves.right"
        } else if isVisualizerOpen {
            symbolName = "waveform.circle.fill"
        } else {
            symbolName = "waveform"
        }

        let badgeCount = (ndiVideo.enabled && ndiVideo.receiverCount > 0) ? ndiVideo.receiverCount : nil

        let accessibilityDescription: String
        if let count = badgeCount {
            accessibilityDescription = "AcidScope, NDI streaming to \(count) receiver\(count == 1 ? "" : "s")"
        } else if isNDIStreamingActive {
            accessibilityDescription = "AcidScope, NDI streaming"
        } else if ndiVideo.enabled {
            accessibilityDescription = "AcidScope, NDI standby"
        } else if isVisualizerOpen {
            accessibilityDescription = "AcidScope, visualizer open"
        } else {
            accessibilityDescription = "AcidScope"
        }

        return Spec(
            symbolName: symbolName,
            badgeCount: badgeCount,
            accessibilityDescription: accessibilityDescription
        )
    }

    public static func spec(for controller: AcidScopeAppController) -> Spec {
        spec(isVisualizerOpen: controller.isVisualizerOpen, ndiVideo: controller.ndiVideo)
    }

    public static func image(for controller: AcidScopeAppController, scale: CGFloat = 2.0) -> NSImage {
        render(spec: spec(for: controller), scale: scale)
    }

    public static func render(spec: Spec, scale: CGFloat = 2.0) -> NSImage {
        let effectiveScale = max(2.0, scale.rounded())
        let cacheKey = CacheKey(spec: spec, scaleInt: Int(effectiveScale))
        if let cached = cache[cacheKey] {
            return cached
        }

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular)
        let baseSymbol = NSImage(systemSymbolName: spec.symbolName, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
        let symbol = baseSymbol?.withSymbolConfiguration(symbolConfig) ?? baseSymbol

        let rawSymbolSize = symbol?.size ?? .zero
        let symbolSize = (rawSymbolSize.width > 0 && rawSymbolSize.height > 0)
            ? rawSymbolSize
            : NSSize(width: 16, height: 14)

        let badgeAttr: NSAttributedString?
        let badgeSize: NSSize
        let width: CGFloat

        if let count = spec.badgeCount {
            let attr = NSAttributedString(
                string: "\(count)",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: NSColor.black
                ]
            )
            let measured = attr.size()
            badgeAttr = attr
            badgeSize = measured
            width = ceil(horizontalPadding * 2 + symbolSize.width + badgeSpacing + ceil(measured.width))
        } else {
            badgeAttr = nil
            badgeSize = .zero
            width = max(height, ceil(horizontalPadding * 2 + symbolSize.width))
        }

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
            let fallback = (symbol?.copy() as? NSImage) ?? NSImage(size: NSSize(width: width, height: height))
            fallback.isTemplate = true
            fallback.accessibilityDescription = spec.accessibilityDescription
            return fallback
        }

        rep.size = NSSize(width: width, height: height)

        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            let fallback = (symbol?.copy() as? NSImage) ?? NSImage(size: NSSize(width: width, height: height))
            fallback.isTemplate = true
            fallback.accessibilityDescription = spec.accessibilityDescription
            return fallback
        }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high

        let symbolX = spec.badgeCount != nil
            ? horizontalPadding
            : floor((width - symbolSize.width) / 2.0)
        let symbolY = floor((height - symbolSize.height) / 2.0)
        let symbolRect = NSRect(origin: NSPoint(x: symbolX, y: symbolY), size: symbolSize)

        symbol?.draw(
            in: symbolRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )

        if let badgeAttr {
            let badgePoint = NSPoint(
                x: horizontalPadding + symbolSize.width + badgeSpacing,
                y: floor((height - badgeSize.height) / 2.0) + 0.5
            )
            badgeAttr.draw(at: badgePoint)
        }

        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        image.isTemplate = true
        image.accessibilityDescription = spec.accessibilityDescription

        if cache.count > maxCacheEntries {
            cache.removeAll(keepingCapacity: true)
        }
        cache[cacheKey] = image
        return image
    }
}
