import AppKit
import CoreGraphics
import Foundation

public enum RenderResolutionPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case hd720
    case fhd1080
    case qhd1440
    case uhd4k

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return "Auto (Match Display)"
        case .hd720: return "720p (1280×720)"
        case .fhd1080: return "1080p (1920×1080)"
        case .qhd1440: return "1440p (2560×1440)"
        case .uhd4k: return "4K (3840×2160)"
        }
    }

    public var fixedSize: (width: Int, height: Int)? {
        switch self {
        case .auto: return nil
        case .hd720: return (1280, 720)
        case .fhd1080: return (1920, 1080)
        case .qhd1440: return (2560, 1440)
        case .uhd4k: return (3840, 2160)
        }
    }
}

public enum RenderResolutionResolver: Sendable {
    private static let kNativeDisplayModeFlag: UInt32 = 0x0200_0000 // kDisplayModeNativeFlag

    public static func resolve(
        preset: RenderResolutionPreset,
        isVisualizerOpen: Bool,
        drawableSize: CGSize,
        nativeDisplaySize: CGSize?,
        previewFallbackSize: (width: Int, height: Int) = (1280, 720),
        maxAutoDimension: Int = 5120,
        headlessNDISize: (width: Int, height: Int)? = nil
    ) -> (width: Int, height: Int) {
        if let fixed = preset.fixedSize {
            return fixed
        }
        if !isVisualizerOpen {
            if let headlessNDISize {
                return (max(16, headlessNDISize.width & ~1), max(16, headlessNDISize.height & ~1))
            }
            return previewFallbackSize
        }

        var w: Double
        var h: Double
        if drawableSize.width >= 16 && drawableSize.height >= 16 {
            w = Double(drawableSize.width)
            h = Double(drawableSize.height)
        } else if let native = nativeDisplaySize, native.width >= 16 && native.height >= 16 {
            w = Double(native.width)
            h = Double(native.height)
        } else {
            return previewFallbackSize
        }

        if let native = nativeDisplaySize, native.width >= 16 && native.height >= 16 {
            let capW: Double
            let capH: Double
            if (w >= h) == (native.width >= native.height) {
                capW = Double(native.width)
                capH = Double(native.height)
            } else {
                capW = Double(native.height)
                capH = Double(native.width)
            }
            if w > capW || h > capH {
                let scale = min(capW / w, capH / h)
                w *= scale
                h *= scale
            }
        } else {
            let maxSide = max(w, h)
            let limit = Double(max(16, maxAutoDimension))
            if maxSide > limit {
                let scale = limit / maxSide
                w *= scale
                h *= scale
            }
        }

        let alignedW = max(16, Int(w.rounded()) & ~1)
        let alignedH = max(16, Int(h.rounded()) & ~1)
        return (alignedW, alignedH)
    }

    public static func nativePixelSize(for screen: NSScreen) -> CGSize? {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        let displayID = CGDirectDisplayID(num.uint32Value)
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanFalse] as CFDictionary
        if let modes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] {
            var largestNative: CGSize?
            var largestArea = 0
            for mode in modes where (mode.ioFlags & kNativeDisplayModeFlag) != 0 {
                let area = mode.pixelWidth * mode.pixelHeight
                if area > largestArea {
                    largestArea = area
                    largestNative = CGSize(width: mode.pixelWidth, height: mode.pixelHeight)
                }
            }
            if let largestNative {
                return largestNative
            }
        }
        if let currentMode = CGDisplayCopyDisplayMode(displayID) {
            return CGSize(width: currentMode.pixelWidth, height: currentMode.pixelHeight)
        }
        return nil
    }
}
