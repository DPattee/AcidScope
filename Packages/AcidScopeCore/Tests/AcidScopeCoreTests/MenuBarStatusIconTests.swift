import AppKit
import Testing
@testable import AcidScopeControl

@MainActor
struct MenuBarStatusIconTests {
    @Test func imageReturnsCachedTemplateBitmap() throws {
        let first = MenuBarStatusIcon.image(scale: 2.0)
        let second = MenuBarStatusIcon.image(scale: 2.0)

        #expect(first === second)
        #expect(first.isTemplate)
        #expect(first.size == NSSize(width: 22.0, height: 18.0))
        #expect(first.accessibilityDescription == "AcidScope")

        let rep = try #require(first.representations.compactMap { $0 as? NSBitmapImageRep }.first)
        #expect(rep.pixelsWide == 44)
        #expect(rep.pixelsHigh == 36)
    }

    @Test func renderedWaveformIsCenteredSymmetricAndFreeOfStatusCues() throws {
        let image = MenuBarStatusIcon.image(scale: 2.0)
        let rep = try #require(image.representations.compactMap { $0 as? NSBitmapImageRep }.first)

        // Central peak band, lower trough band, and left/right tail bands should all have ink.
        // Note: NSBitmapImageRep pixel rows are top-down (y = 0 at top).
        #expect(nonZeroAlphaPixelCount(in: rep, xRange: 16..<28, yRange: 4..<14) > 0)
        #expect(nonZeroAlphaPixelCount(in: rep, xRange: 10..<34, yRange: 22..<32) > 0)
        #expect(nonZeroAlphaPixelCount(in: rep, xRange: 2..<10, yRange: 15..<23) > 0)
        #expect(nonZeroAlphaPixelCount(in: rep, xRange: 34..<42, yRange: 15..<23) > 0)

        // Left and right halves should match closely with no broadcast arcs or badge numbers.
        let midX = rep.pixelsWide / 2
        let leftMass = totalAlphaMass(in: rep, xRange: 0..<midX, yRange: 0..<rep.pixelsHigh)
        let rightMass = totalAlphaMass(in: rep, xRange: midX..<rep.pixelsWide, yRange: 0..<rep.pixelsHigh)
        #expect(abs(leftMass - rightMass) <= 1.0)

        // Top-right corner (where the old status dot lived) must stay completely empty.
        #expect(nonZeroAlphaPixelCount(in: rep, xRange: 34..<rep.pixelsWide, yRange: 0..<10) == 0)
    }

    private func nonZeroAlphaPixelCount(
        in rep: NSBitmapImageRep,
        xRange: Range<Int>,
        yRange: Range<Int>
    ) -> Int {
        var count = 0
        for y in yRange {
            for x in xRange {
                if let color = rep.colorAt(x: x, y: y), color.alphaComponent > 0.01 {
                    count += 1
                }
            }
        }
        return count
    }

    private func totalAlphaMass(
        in rep: NSBitmapImageRep,
        xRange: Range<Int>,
        yRange: Range<Int>
    ) -> Double {
        var total = 0.0
        for y in yRange {
            for x in xRange {
                if let color = rep.colorAt(x: x, y: y) {
                    total += Double(color.alphaComponent)
                }
            }
        }
        return total
    }
}
