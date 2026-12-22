import AcidScopeProtocol
import SwiftUI

struct VUMeterView: View {
    let levels: AudioLevels
    let palette: AcidScopePalette
    var showBandMonitors: Bool = true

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
        let segments = 20
        let litRMS = Int((min(max(rms * 1.4, 0), 1) * Double(segments)).rounded())
        let peakIdx = Int((min(max(peak, 0), 1) * Double(segments - 1)).rounded())

        return HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.usesNativeChrome ? palette.secondaryText : palette.secondaryAccent)
                .frame(width: 12)
            HStack(spacing: 2) {
                ForEach(0..<segments, id: \.self) { idx in
                    let isLit = idx < litRMS || (idx == peakIdx && peak > 0.02)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(segmentColor(idx: idx, total: segments, isLit: isLit))
                        .frame(height: 8)
                }
            }
        }
    }

    private func bandBar(label: String, value: Double, color: Color) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .fixedSize()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(palette.meterTrack)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(color.opacity(0.9))
                        .frame(width: max(0, geo.size.width * min(max(value, 0), 1)))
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
