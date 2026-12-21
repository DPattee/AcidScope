import AcidScopeControl
import AcidScopeProtocol
import SwiftUI

struct VUMeterView: View {
    let levels: AudioLevels
    let themeMode: UIThemeMode

    var body: some View {
        VStack(spacing: 4) {
            meterRow(label: "L", rms: levels.rmsL, peak: levels.peakL)
            meterRow(label: "R", rms: levels.rmsR, peak: levels.peakR)
            HStack(spacing: 8) {
                bandBar(label: "B", value: levels.bass, color: AcidScopeTheme.phosphorGreen)
                bandBar(label: "M", value: levels.mid, color: AcidScopeTheme.amber)
                bandBar(label: "T", value: levels.treble, color: .cyan)
            }
            .padding(.top, 2)
        }
    }

    private func meterRow(label: String, rms: Double, peak: Double) -> some View {
        let segments = 20
        let litRMS = Int((min(max(rms * 1.4, 0), 1) * Double(segments)).rounded())
        let peakIdx = Int((min(max(peak, 0), 1) * Double(segments - 1)).rounded())

        return HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(themeMode == .acid90s ? AcidScopeTheme.amber : .secondary)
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
                .foregroundStyle(.secondary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.white.opacity(0.08))
                    RoundedRectangle(cornerRadius: 1)
                        .fill(color.opacity(0.85))
                        .frame(width: max(0, geo.size.width * min(max(value, 0), 1)))
                }
            }
            .frame(height: 5)
        }
    }

    private func segmentColor(idx: Int, total: Int, isLit: Bool) -> Color {
        guard isLit else {
            return Color.white.opacity(themeMode == .acid90s ? 0.07 : 0.12)
        }
        let ratio = Double(idx) / Double(max(total - 1, 1))
        if ratio > 0.85 {
            return AcidScopeTheme.hotRed
        } else if ratio > 0.65 {
            return AcidScopeTheme.amber
        }
        return themeMode == .acid90s ? AcidScopeTheme.phosphorGreen : .green
    }
}
