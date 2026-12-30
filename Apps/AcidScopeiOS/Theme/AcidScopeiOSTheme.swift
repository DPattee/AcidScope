import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

struct AcidScopeiOSPalette {
    let usesNativeChrome: Bool
    let windowBackground: Color
    let panelSurface: Color
    let cardSurface: Color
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
}

enum AcidScopeiOSTheme {
    static func palette(
        for mode: RemoteThemeMode,
        appearance: RemoteAppearanceMode,
        system: ColorScheme
    ) -> AcidScopeiOSPalette {
        palette(for: mode, colorScheme: appearance.resolvedColorScheme(system: system))
    }

    static func palette(
        for mode: RemoteThemeMode,
        colorScheme: ColorScheme
    ) -> AcidScopeiOSPalette {
        let isDark = colorScheme == .dark
        switch mode {
        case .jazz:
            return isDark ? jazzDark : jazzLight
        case .outrun:
            return isDark ? outrunDark : outrunLight
        case .nativeiOS:
            return nativeiOS(isDark: isDark)
        }
    }

    // MARK: - Jazz ("90s Solo Cup Swoosh")

    private static let jazzDark = AcidScopeiOSPalette(
        usesNativeChrome: false,
        windowBackground: Color(hex: 0x0F0E1A),
        panelSurface: Color(hex: 0x171628),
        cardSurface: Color(hex: 0x1F1E36),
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
        vuPeak: Color(hex: 0xF472B6)
    )

    private static let jazzLight = AcidScopeiOSPalette(
        usesNativeChrome: false,
        windowBackground: Color(hex: 0xF7F8FA),
        panelSurface: Color(hex: 0xECF2F5),
        cardSurface: Color(hex: 0xFFFFFF),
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
        vuPeak: Color(hex: 0xDB2777)
    )

    // MARK: - Outrun ("80s Synthwave Sunset")

    private static let outrunDark = AcidScopeiOSPalette(
        usesNativeChrome: false,
        windowBackground: Color(hex: 0x0B0516),
        panelSurface: Color(hex: 0x150A28),
        cardSurface: Color(hex: 0x1D0F36),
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
        vuPeak: Color(hex: 0xFF2A85)
    )

    private static let outrunLight = AcidScopeiOSPalette(
        usesNativeChrome: false,
        windowBackground: Color(hex: 0xFFF3F0),
        panelSurface: Color(hex: 0xFCE4E8),
        cardSurface: Color(hex: 0xFFFFFF),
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
        vuPeak: Color(hex: 0xD91668)
    )

    // MARK: - Native iOS

    private static func nativeiOS(isDark: Bool) -> AcidScopeiOSPalette {
        AcidScopeiOSPalette(
            usesNativeChrome: true,
            windowBackground: Color(uiColor: .systemGroupedBackground),
            panelSurface: Color(uiColor: .secondarySystemGroupedBackground),
            cardSurface: Color(uiColor: .secondarySystemGroupedBackground),
            lcdBackground: Color(uiColor: .tertiarySystemGroupedBackground),
            bezel: Color(uiColor: .separator),
            lcdBorder: Color(uiColor: .separator),
            primaryText: .primary,
            secondaryText: .secondary,
            accent: .accentColor,
            accentForeground: .white,
            secondaryAccent: .secondary,
            tertiaryAccent: .cyan,
            warning: .orange,
            warningForeground: .white,
            danger: .red,
            controlFill: isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.06),
            meterTrack: isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.12),
            vuLow: .green,
            vuMid: .orange,
            vuPeak: .red
        )
    }
}
