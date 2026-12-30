import AcidScopeProtocol
import AppKit
import ImageIO
import WidgetKit

struct AcidScopeWidgetEntry: TimelineEntry {
    let date: Date
    let state: WidgetSharedState
    let isHostRunning: Bool
    let thumbnail: NSImage?
    let isPlaceholder: Bool

    static func placeholder(date: Date = .now) -> AcidScopeWidgetEntry {
        AcidScopeWidgetEntry(
            date: date,
            state: .placeholder,
            isHostRunning: true,
            thumbnail: nil,
            isPlaceholder: true
        )
    }

    static func notRunning(date: Date = .now, lastState: WidgetSharedState? = nil) -> AcidScopeWidgetEntry {
        var state = lastState ?? WidgetSharedState(isRunning: false)
        state.isRunning = false
        return AcidScopeWidgetEntry(
            date: date,
            state: state,
            isHostRunning: false,
            thumbnail: nil,
            isPlaceholder: false
        )
    }
}

struct AcidScopeWidgetTimelineProvider: TimelineProvider {
    private static let safetyRefreshInterval: TimeInterval = 300
    private static let thumbnailMaxPixelSize: Int = 480

    func placeholder(in context: Context) -> AcidScopeWidgetEntry {
        .placeholder()
    }

    func getSnapshot(in context: Context, completion: @escaping (AcidScopeWidgetEntry) -> Void) {
        let entry = loadEntry(forPreview: context.isPreview)
        completion(entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AcidScopeWidgetEntry>) -> Void) {
        let entry = loadEntry(forPreview: false)
        let nextRefresh = Date().addingTimeInterval(Self.safetyRefreshInterval)
        let timeline = Timeline(entries: [entry], policy: .after(nextRefresh))
        completion(timeline)
    }

    private func loadEntry(forPreview: Bool) -> AcidScopeWidgetEntry {
        guard let containerURL = AcidScopeAppGroupConstants.defaultContainerURL() else {
            return forPreview ? .placeholder() : .notRunning()
        }

        let storage = WidgetAppGroupStorage(containerURL: containerURL)
        guard let state = storage.readState() else {
            return forPreview ? .placeholder() : .notRunning()
        }

        let hostAlive = Self.isHostProcessRunning(bundleIdentifier: state.hostBundleIdentifier)
        guard state.isRunning && hostAlive else {
            return forPreview ? .placeholder() : .notRunning(lastState: state)
        }

        let thumbnail = state.hasThumbnail ? Self.loadThumbnail(from: storage.thumbnailURL) : nil
        return AcidScopeWidgetEntry(
            date: .now,
            state: state,
            isHostRunning: true,
            thumbnail: thumbnail,
            isPlaceholder: false
        )
    }

    static func isHostProcessRunning(bundleIdentifier: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    private static func loadThumbnail(from url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailMaxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
