import AcidScopeProtocol
import SwiftUI

/// High-efficiency Canvas-rendered stereo segmented VU meter + optional 3-band monitors.
/// Replaces 40+ SwiftUI `RoundedRectangle` and `GeometryReader` view nodes with a single
/// immediate-mode `Canvas` pass, eliminating SwiftUI view-graph diffing at 15 Hz.
struct VUMeterView: View {
    let levels: AudioLevels
    let palette: AcidScopePalette
    var showBandMonitors: Bool = true

    private static let segmentCount = 20

    var body: some View {
        VStack(spacing: 4) {
            meterRow(label: "L", rms: levels.rmsL, peak: levels.peakL)
            meterRow(label: "R", rms: levels.rmsR, peak: levels.peakR)
            if showBandMonitors {
                HStack(spacing: 8) {
                    bandBar(label: "Bass", value: levels.bass, color: palette.vuLow)
                    bandBar(label: "Mid", value: levels.mid, color: palette.vuMid)
                    bandBar(label: "Treble", value: levels.treble, color: palette.tertiaryAccent)
                }
                .padding(.top, 2)
            }
        }
    }

    private func meterRow(label: String, rms: Double, peak: Double) -> some View {
        let segments = Self.segmentCount
        let litRMS = Int((min(max(rms * 1.4, 0), 1) * Double(segments)).rounded())
        let peakIdx = Int((min(max(peak, 0), 1) * Double(segments - 1)).rounded())
        let showPeak = peak > 0.02

        return HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.usesNativeChrome ? palette.secondaryText : palette.secondaryAccent)
                .frame(width: 12)

            Canvas { context, size in
                let gap: CGFloat = 2
                let totalGaps = gap * CGFloat(segments - 1)
                let segW = max(1, (size.width - totalGaps) / CGFloat(segments))
                let segH = size.height

                for idx in 0..<segments {
                    let isLit = idx < litRMS || (showPeak && idx == peakIdx)
                    let x = CGFloat(idx) * (segW + gap)
                    let rect = CGRect(x: x, y: 0, width: segW, height: segH)
                    let path = Path(roundedRect: rect, cornerRadius: 1)
                    context.fill(path, with: .color(segmentColor(idx: idx, total: segments, isLit: isLit)))
                }
            }
            .frame(height: 8)
        }
    }

    private func bandBar(label: String, value: Double, color: Color) -> some View {
        let clamped = min(max(value, 0), 1)
        return HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .fixedSize()
            Canvas { context, size in
                let fullRect = CGRect(origin: .zero, size: size)
                context.fill(Path(roundedRect: fullRect, cornerRadius: 1), with: .color(palette.meterTrack))
                let fillW = size.width * clamped
                if fillW > 0.5 {
                    let fillRect = CGRect(x: 0, y: 0, width: fillW, height: size.height)
                    context.fill(Path(roundedRect: fillRect, cornerRadius: 1), with: .color(color.opacity(0.9)))
                }
            }
            .frame(height: 5)
        }
    }

    private func segmentColor(idx: Int, total: Int, isLit: Bool) -> Color {
        guard isLit else {
            return palette.meterTrack
        }
        let ratio = Double(idx) / Double(max(total - 1, 1))
        if ratio > 0.85 {
            return palette.vuPeak
        } else if ratio > 0.65 {
            return palette.vuMid
        }
        return palette.vuLow
    }
}
