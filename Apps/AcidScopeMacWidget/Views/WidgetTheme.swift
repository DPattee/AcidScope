import SwiftUI

private extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

struct WidgetPalette {
    let backgroundStart: Color
    let backgroundEnd: Color
    let surface: Color
    let surfaceBorder: Color
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let accentForeground: Color
    let secondaryAccent: Color
    let warning: Color
    let danger: Color
    let ndiActive: Color
    let usesDarkBackdrop: Bool

    static func resolve(
        themeMode: String,
        appearanceMode: String,
        systemScheme: ColorScheme
    ) -> WidgetPalette {
        let isDark: Bool
        switch appearanceMode.lowercased() {
        case "light":
            isDark = false
        case "dark":
            isDark = true
        default:
            isDark = systemScheme == .dark
        }

        switch themeMode.lowercased() {
        case "outrun":
            return isDark ? outrunDark : outrunLight
        case "nativemac":
            return nativeMac(isDark: isDark)
        default:
            return isDark ? jazzDark : jazzLight
        }
    }

    private static let jazzDark = WidgetPalette(
        backgroundStart: Color(hex: 0x0F0E1A),
        backgroundEnd: Color(hex: 0x1B1733),
        surface: Color(hex: 0x1F1E36, alpha: 0.88),
        surfaceBorder: Color(hex: 0x18DCE2, alpha: 0.30),
        primaryText: Color(hex: 0xF2F6FA),
        secondaryText: Color(hex: 0xA8A4CE),
        accent: Color(hex: 0x18DCE2),
        accentForeground: Color(hex: 0x091920),
        secondaryAccent: Color(hex: 0xA970FF),
        warning: Color(hex: 0xFBBF24),
        danger: Color(hex: 0xFB4F78),
        ndiActive: Color(hex: 0x22C55E),
        usesDarkBackdrop: true
    )

    private static let jazzLight = WidgetPalette(
        backgroundStart: Color(hex: 0xECF2F5),
        backgroundEnd: Color(hex: 0xE2F1F5),
        surface: Color(hex: 0xFFFFFF, alpha: 0.84),
        surfaceBorder: Color(hex: 0x00A3AE, alpha: 0.28),
        primaryText: Color(hex: 0x231942),
        secondaryText: Color(hex: 0x5E548E),
        accent: Color(hex: 0x009CA6),
        accentForeground: Color(hex: 0xFFFFFF),
        secondaryAccent: Color(hex: 0x6D28D9),
        warning: Color(hex: 0xD97706),
        danger: Color(hex: 0xDC265A),
        ndiActive: Color(hex: 0x15803D),
        usesDarkBackdrop: false
    )

    private static let outrunDark = WidgetPalette(
        backgroundStart: Color(hex: 0x0B0516),
        backgroundEnd: Color(hex: 0x240B38),
        surface: Color(hex: 0x1D0F36, alpha: 0.88),
        surfaceBorder: Color(hex: 0xFF2A85, alpha: 0.35),
        primaryText: Color(hex: 0xFFF0F8),
        secondaryText: Color(hex: 0xC19AE0),
        accent: Color(hex: 0xFF2A85),
        accentForeground: Color(hex: 0xFFFFFF),
        secondaryAccent: Color(hex: 0xFF9E00),
        warning: Color(hex: 0xFFBE0B),
        danger: Color(hex: 0xFF2E54),
        ndiActive: Color(hex: 0x00F0FF),
        usesDarkBackdrop: true
    )

    private static let outrunLight = WidgetPalette(
        backgroundStart: Color(hex: 0xFFF3F0),
        backgroundEnd: Color(hex: 0xFCE4E8),
        surface: Color(hex: 0xFFFFFF, alpha: 0.86),
        surfaceBorder: Color(hex: 0xE01B6A, alpha: 0.30),
        primaryText: Color(hex: 0x240B36),
        secondaryText: Color(hex: 0x784A7E),
        accent: Color(hex: 0xD91668),
        accentForeground: Color(hex: 0xFFFFFF),
        secondaryAccent: Color(hex: 0xD96B00),
        warning: Color(hex: 0xC97A00),
        danger: Color(hex: 0xC81D3A),
        ndiActive: Color(hex: 0x008FA3),
        usesDarkBackdrop: false
    )

    private static func nativeMac(isDark: Bool) -> WidgetPalette {
        WidgetPalette(
            backgroundStart: isDark ? Color(hex: 0x1C1C1E) : Color(hex: 0xF5F5F7),
            backgroundEnd: isDark ? Color(hex: 0x262629) : Color(hex: 0xE9E9ED),
            surface: isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.05),
            surfaceBorder: Color.secondary.opacity(0.25),
            primaryText: isDark ? .white : .black,
            secondaryText: .secondary,
            accent: .accentColor,
            accentForeground: .white,
            secondaryAccent: .cyan,
            warning: .orange,
            danger: .red,
            ndiActive: .green,
            usesDarkBackdrop: isDark
        )
    }
}
