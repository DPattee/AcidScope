import AcidScopeControl
import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

extension UIAppearanceMode {
    var preferredColorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }

    func resolvedColorScheme(system: ColorScheme) -> ColorScheme {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return system
        }
    }
}

struct AcidScopePalette {
    let usesNativeChrome: Bool
    let windowBackground: Color
    let panelSurface: Color
    let cardSurface: Color
    let tabWellBackground: Color
    let listBackground: Color
    let lcdBackground: Color
    let bezel: Color
    let lcdBorder: Color
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let accentForeground: Color
    let secondaryAccent: Color
    let tertiaryAccent: Color
    let warning: Color
    let warningForeground: Color
    let danger: Color
    let controlFill: Color
    let meterTrack: Color
    let vuLow: Color
    let vuMid: Color
    let vuPeak: Color
    let hudBackground: Color
    let hudBorder: Color
    let hudText: Color
    let swatchColors: [Color]
}

extension EnvironmentValues {
    @Entry var acidScopePalette: AcidScopePalette = AcidScopeTheme.palette(for: .jazz, colorScheme: .dark)
}

struct AcidScopeStatusBadge: View {
    let label: String
    let color: Color

    var body: some View {
        Text(label)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

struct AcidScopeLabeledSliderRow: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    let unit: String
    let labelWidth: CGFloat
    let valueWidth: CGFloat
    let palette: AcidScopePalette
    let onChange: @MainActor @Sendable (Double) -> Void

    init(
        label: String,
        value: Double,
        range: ClosedRange<Double>,
        unit: String,
        labelWidth: CGFloat = 120,
        valueWidth: CGFloat = 56,
        palette: AcidScopePalette,
        onChange: @escaping @MainActor @Sendable (Double) -> Void
    ) {
        self.label = label
        self.value = value
        self.range = range
        self.unit = unit
        self.labelWidth = labelWidth
        self.valueWidth = valueWidth
        self.palette = palette
        self.onChange = onChange
    }

    var body: some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(palette.primaryText)
                .frame(width: labelWidth, alignment: .leading)
            Slider(value: Binding(get: { value }, set: onChange), in: range)
            Text(String(format: "%.1f%@", value, unit))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.primaryText)
                .frame(width: valueWidth, alignment: .trailing)
        }
    }
}

enum AcidScopeTheme {
    static func palette(
        for mode: UIThemeMode,
        appearance: UIAppearanceMode,
        system: ColorScheme
    ) -> AcidScopePalette {
        palette(for: mode, colorScheme: appearance.resolvedColorScheme(system: system))
    }

    static func palette(
        for mode: UIThemeMode,
        colorScheme: ColorScheme
    ) -> AcidScopePalette {
        let isDark = colorScheme == .dark
        switch mode {
        case .jazz:
            return isDark ? jazzDark : jazzLight
        case .outrun:
            return isDark ? outrunDark : outrunLight
        case .nativeMac:
            return nativeMac(isDark: isDark)
        }
    }

    // MARK: - Jazz ("90s Solo Cup Swoosh")

    private static let jazzDark = AcidScopePalette(
        usesNativeChrome: false,
        windowBackground: Color(hex: 0x0F0E1A),
        panelSurface: Color(hex: 0x171628),
        cardSurface: Color(hex: 0x1F1E36),
        tabWellBackground: Color(hex: 0x171628),
        listBackground: Color(hex: 0x131222),
        lcdBackground: Color(hex: 0x0A141D),
        bezel: Color(hex: 0x333258),
        lcdBorder: Color(hex: 0x1CE3E8, alpha: 0.42),
        primaryText: Color(hex: 0xF2F6FA),
        secondaryText: Color(hex: 0xA19EC9),
        accent: Color(hex: 0x18DCE2),
        accentForeground: Color(hex: 0x091920),
        secondaryAccent: Color(hex: 0xA970FF),
        tertiaryAccent: Color(hex: 0xF472B6),
        warning: Color(hex: 0xFBBF24),
        warningForeground: Color(hex: 0x1A1200),
        danger: Color(hex: 0xFB4F78),
        controlFill: Color.white.opacity(0.09),
        meterTrack: Color(hex: 0x18DCE2, alpha: 0.15),
        vuLow: Color(hex: 0x18DCE2),
        vuMid: Color(hex: 0xA970FF),
        vuPeak: Color(hex: 0xF472B6),
        hudBackground: Color(hex: 0x0F0E1A, alpha: 0.86),
        hudBorder: Color(hex: 0x18DCE2, alpha: 0.55),
        hudText: Color(hex: 0xF2F6FA),
        swatchColors: [Color(hex: 0x18DCE2), Color(hex: 0xA970FF), Color(hex: 0xF472B6), Color(hex: 0x171628)]
    )

    private static let jazzLight = AcidScopePalette(
        usesNativeChrome: false,
        windowBackground: Color(hex: 0xF7F8FA),
        panelSurface: Color(hex: 0xECF2F5),
        cardSurface: Color(hex: 0xFFFFFF),
        tabWellBackground: Color(hex: 0xECF2F5),
        listBackground: Color(hex: 0xFAFCFD),
        lcdBackground: Color(hex: 0xE2F5F6),
        bezel: Color(hex: 0xBDD6DE),
        lcdBorder: Color(hex: 0x00A3AE, alpha: 0.45),
        primaryText: Color(hex: 0x231942),
        secondaryText: Color(hex: 0x5E548E),
        accent: Color(hex: 0x009CA6),
        accentForeground: Color(hex: 0xFFFFFF),
        secondaryAccent: Color(hex: 0x6D28D9),
        tertiaryAccent: Color(hex: 0xC026D3),
        warning: Color(hex: 0xD97706),
        warningForeground: Color(hex: 0xFFFFFF),
        danger: Color(hex: 0xDC265A),
        controlFill: Color(hex: 0x231942, alpha: 0.08),
        meterTrack: Color(hex: 0x231942, alpha: 0.12),
        vuLow: Color(hex: 0x00A8B5),
        vuMid: Color(hex: 0x7C3AED),
        vuPeak: Color(hex: 0xDB2777),
        hudBackground: Color(hex: 0xF7F8FA, alpha: 0.92),
        hudBorder: Color(hex: 0x009CA6, alpha: 0.55),
        hudText: Color(hex: 0x231942),
        swatchColors: [Color(hex: 0x009CA6), Color(hex: 0x6D28D9), Color(hex: 0xC026D3), Color(hex: 0xECF2F5)]
    )

    // MARK: - Outrun ("80s Synthwave Sunset")

    private static let outrunDark = AcidScopePalette(
        usesNativeChrome: false,
        windowBackground: Color(hex: 0x0B0516),
        panelSurface: Color(hex: 0x150A28),
        cardSurface: Color(hex: 0x1D0F36),
        tabWellBackground: Color(hex: 0x150A28),
        listBackground: Color(hex: 0x100720),
        lcdBackground: Color(hex: 0x080312),
        bezel: Color(hex: 0x3E1D6B),
        lcdBorder: Color(hex: 0xFF2A85, alpha: 0.45),
        primaryText: Color(hex: 0xFFF0F8),
        secondaryText: Color(hex: 0xB48ED4),
        accent: Color(hex: 0xFF2A85),
        accentForeground: Color(hex: 0xFFFFFF),
        secondaryAccent: Color(hex: 0xFF9E00),
        tertiaryAccent: Color(hex: 0x00F0FF),
        warning: Color(hex: 0xFFBE0B),
        warningForeground: Color(hex: 0x1B1100),
        danger: Color(hex: 0xFF2E54),
        controlFill: Color.white.opacity(0.09),
        meterTrack: Color(hex: 0xFF2A85, alpha: 0.15),
        vuLow: Color(hex: 0x00F0FF),
        vuMid: Color(hex: 0xFF9E00),
        vuPeak: Color(hex: 0xFF2A85),
        hudBackground: Color(hex: 0x0B0516, alpha: 0.86),
        hudBorder: Color(hex: 0xFF2A85, alpha: 0.60),
        hudText: Color(hex: 0xFFF0F8),
        swatchColors: [Color(hex: 0xFF2A85), Color(hex: 0xFF9E00), Color(hex: 0x00F0FF), Color(hex: 0x150A28)]
    )

    private static let outrunLight = AcidScopePalette(
        usesNativeChrome: false,
        windowBackground: Color(hex: 0xFFF3F0),
        panelSurface: Color(hex: 0xFCE4E8),
        cardSurface: Color(hex: 0xFFFFFF),
        tabWellBackground: Color(hex: 0xFCE4E8),
        listBackground: Color(hex: 0xFFF8F6),
        lcdBackground: Color(hex: 0xFFF0DC),
        bezel: Color(hex: 0xE8B8C8),
        lcdBorder: Color(hex: 0xE01B6A, alpha: 0.40),
        primaryText: Color(hex: 0x240B36),
        secondaryText: Color(hex: 0x784A7E),
        accent: Color(hex: 0xD91668),
        accentForeground: Color(hex: 0xFFFFFF),
        secondaryAccent: Color(hex: 0xD96B00),
        tertiaryAccent: Color(hex: 0x008FA3),
        warning: Color(hex: 0xC97A00),
        warningForeground: Color(hex: 0xFFFFFF),
        danger: Color(hex: 0xC81D3A),
        controlFill: Color(hex: 0x240B36, alpha: 0.08),
        meterTrack: Color(hex: 0x240B36, alpha: 0.12),
        vuLow: Color(hex: 0x0099B0),
        vuMid: Color(hex: 0xE67E00),
        vuPeak: Color(hex: 0xD91668),
        hudBackground: Color(hex: 0xFFF3F0, alpha: 0.92),
        hudBorder: Color(hex: 0xD91668, alpha: 0.55),
        hudText: Color(hex: 0x240B36),
        swatchColors: [Color(hex: 0xD91668), Color(hex: 0xD96B00), Color(hex: 0x008FA3), Color(hex: 0xFCE4E8)]
    )

    // MARK: - Native macOS

    private static func nativeMac(isDark: Bool) -> AcidScopePalette {
        AcidScopePalette(
            usesNativeChrome: true,
            windowBackground: Color(nsColor: .windowBackgroundColor),
            panelSurface: Color(nsColor: .controlBackgroundColor),
            cardSurface: Color(nsColor: .controlBackgroundColor),
            tabWellBackground: isDark ? Color.black.opacity(0.28) : Color.black.opacity(0.06),
            listBackground: Color(nsColor: .textBackgroundColor),
            lcdBackground: Color(nsColor: .textBackgroundColor),
            bezel: Color.secondary.opacity(0.28),
            lcdBorder: Color.secondary.opacity(0.22),
            primaryText: .primary,
            secondaryText: .secondary,
            accent: .accentColor,
            accentForeground: .white,
            secondaryAccent: .secondary,
            tertiaryAccent: .cyan,
            warning: .orange,
            warningForeground: .white,
            danger: .red,
            controlFill: isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.07),
            meterTrack: isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.12),
            vuLow: .green,
            vuMid: .orange,
            vuPeak: .red,
            hudBackground: isDark ? Color.black.opacity(0.76) : Color.white.opacity(0.88),
            hudBorder: Color.secondary.opacity(0.35),
            hudText: isDark ? .white : .black,
            swatchColors: [.accentColor, .green, .orange, Color(nsColor: .controlBackgroundColor)]
        )
    }
}

struct AcidScopeGroupBoxStyle: GroupBoxStyle {
    let palette: AcidScopePalette

    func makeBody(configuration: Configuration) -> some View {
        if palette.usesNativeChrome {
            GroupBox {
                configuration.content
            } label: {
                configuration.label
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                configuration.label
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .padding(.horizontal, 2)
                configuration.content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(palette.cardSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(palette.bezel, lineWidth: 1)
                    )
            }
        }
    }
}

struct AcidScopeCollapsibleGroupBox<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    let palette: AcidScopePalette
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12, height: 12)
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                if palette.usesNativeChrome {
                    GroupBox {
                        content()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .groupBoxStyle(.automatic)
                } else {
                    content()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(palette.cardSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(palette.bezel, lineWidth: 1)
                        )
                }
            }
        }
    }
}

struct AcidScopeTabbedBox<Tab: Identifiable & Hashable, TabLabel: View, Content: View>: View {
    let tabs: [Tab]
    let selectedTab: Tab
    let palette: AcidScopePalette
    let onSelect: (Tab) -> Void
    @ViewBuilder let tabLabel: (Tab, Bool) -> TabLabel
    @ViewBuilder let content: () -> Content
    @State private var hoveredTab: Tab?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                    let isSelected = tab == selectedTab
                    let isHovered = hoveredTab == tab
                    let showLeadingDivider = index > 0
                    let isAdjacentToSelected = index > 0 && (tabs[index - 1] == selectedTab || isSelected)

                    Button {
                        onSelect(tab)
                    } label: {
                        tabLabel(tab, isSelected)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .foregroundStyle(
                                isSelected
                                    ? palette.accent
                                    : (isHovered ? palette.primaryText : palette.secondaryText)
                            )
                            .background {
                                if isSelected {
                                    palette.cardSurface
                                } else {
                                    ZStack {
                                        palette.tabWellBackground
                                        if isHovered {
                                            palette.controlFill.opacity(0.45)
                                        }
                                    }
                                }
                            }
                            .overlay(alignment: .top) {
                                if isSelected {
                                    Rectangle()
                                        .fill(palette.accent)
                                        .frame(height: 3)
                                }
                            }
                            .overlay(alignment: .bottom) {
                                if !isSelected {
                                    Rectangle()
                                        .fill(palette.bezel)
                                        .frame(height: 1)
                                }
                            }
                            .overlay(alignment: .leading) {
                                if showLeadingDivider {
                                    Rectangle()
                                        .fill(isAdjacentToSelected ? palette.bezel : palette.bezel.opacity(0.45))
                                        .frame(width: 1)
                                        .padding(.vertical, isAdjacentToSelected ? 0 : 6)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        if hovering {
                            hoveredTab = tab
                        } else if hoveredTab == tab {
                            hoveredTab = nil
                        }
                    }
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                }
            }

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
        .background(palette.cardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(palette.bezel, lineWidth: 1)
        )
    }
}
