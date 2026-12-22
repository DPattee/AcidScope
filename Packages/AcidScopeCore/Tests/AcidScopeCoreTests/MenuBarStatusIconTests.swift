import AcidScopeProtocol
import AppKit
import Testing
@testable import AcidScopeControl

@MainActor
struct MenuBarStatusIconTests {
    @Test func specCoversAllStatusStates() {
        let idle = MenuBarStatusIcon.spec(isVisualizerOpen: false, ndiVideo: NDIVideoState())
        #expect(idle.symbolName == "waveform")
        #expect(idle.badgeCount == nil)
        #expect(idle.accessibilityDescription == "AcidScope")

        let local = MenuBarStatusIcon.spec(isVisualizerOpen: true, ndiVideo: NDIVideoState())
        #expect(local.symbolName == "waveform.circle.fill")
        #expect(local.badgeCount == nil)
        #expect(local.accessibilityDescription == "AcidScope, visualizer open")

        let standby = MenuBarStatusIcon.spec(
            isVisualizerOpen: false,
            ndiVideo: NDIVideoState(enabled: true, pauseWhenNoReceivers: true, receiverCount: 0)
        )
        #expect(standby.symbolName == "dot.radiowaves.right")
        #expect(standby.badgeCount == nil)
        #expect(standby.accessibilityDescription == "AcidScope, NDI standby")

        let streamingNoRX = MenuBarStatusIcon.spec(
            isVisualizerOpen: false,
            ndiVideo: NDIVideoState(enabled: true, pauseWhenNoReceivers: false, receiverCount: 0)
        )
        #expect(streamingNoRX.symbolName == "dot.radiowaves.left.and.right")
        #expect(streamingNoRX.badgeCount == nil)
        #expect(streamingNoRX.accessibilityDescription == "AcidScope, NDI streaming")

        let streamingOneRX = MenuBarStatusIcon.spec(
            isVisualizerOpen: false,
            ndiVideo: NDIVideoState(enabled: true, pauseWhenNoReceivers: true, receiverCount: 1)
        )
        #expect(streamingOneRX.symbolName == "dot.radiowaves.left.and.right")
        #expect(streamingOneRX.badgeCount == 1)
        #expect(streamingOneRX.accessibilityDescription == "AcidScope, NDI streaming to 1 receiver")

        let streamingThreeRX = MenuBarStatusIcon.spec(
            isVisualizerOpen: true,
            ndiVideo: NDIVideoState(enabled: true, pauseWhenNoReceivers: true, receiverCount: 3)
        )
        #expect(streamingThreeRX.symbolName == "dot.radiowaves.left.and.right")
        #expect(streamingThreeRX.badgeCount == 3)
        #expect(streamingThreeRX.accessibilityDescription == "AcidScope, NDI streaming to 3 receivers")
    }

    @Test func renderProducesTemplateBitmapWithVisiblePixelsAndBadge() throws {
        let baseSpec = MenuBarStatusIcon.spec(isVisualizerOpen: false, ndiVideo: NDIVideoState())
        let baseImage = MenuBarStatusIcon.render(spec: baseSpec, scale: 2.0)

        #expect(baseImage.isTemplate)
        #expect(baseImage.size.height == 18.0)
        #expect(baseImage.size.width >= 18.0)
        #expect(baseImage.accessibilityDescription == "AcidScope")

        let baseRep = try #require(baseImage.representations.compactMap { $0 as? NSBitmapImageRep }.first)
        #expect(baseRep.pixelsWide == Int(baseImage.size.width * 2.0))
        #expect(baseRep.pixelsHigh == 36)
        #expect(nonZeroAlphaPixelCount(in: baseRep, xRange: 0..<baseRep.pixelsWide) > 0)

        let badgeSpec = MenuBarStatusIcon.spec(
            isVisualizerOpen: false,
            ndiVideo: NDIVideoState(enabled: true, pauseWhenNoReceivers: true, receiverCount: 3)
        )
        let badgeImage = MenuBarStatusIcon.render(spec: badgeSpec, scale: 2.0)

        #expect(badgeImage.isTemplate)
        #expect(badgeImage.size.height == 18.0)
        #expect(badgeImage.size.width > baseImage.size.width)
        #expect(badgeImage.accessibilityDescription == "AcidScope, NDI streaming to 3 receivers")

        let badgeRep = try #require(badgeImage.representations.compactMap { $0 as? NSBitmapImageRep }.first)
        #expect(badgeRep.pixelsWide == Int(badgeImage.size.width * 2.0))
        #expect(badgeRep.pixelsHigh == 36)
        let rightRegionStart = Int(Double(badgeRep.pixelsWide) * 0.7)
        #expect(nonZeroAlphaPixelCount(in: badgeRep, xRange: rightRegionStart..<badgeRep.pixelsWide) > 0)
    }

    private func nonZeroAlphaPixelCount(in rep: NSBitmapImageRep, xRange: Range<Int>) -> Int {
        var count = 0
        for y in 0..<rep.pixelsHigh {
            for x in xRange {
                if let color = rep.colorAt(x: x, y: y), color.alphaComponent > 0.01 {
                    count += 1
                }
            }
        }
        return count
    }
}
