import AcidScopeControl
import SwiftUI

enum AcidScopeTheme {
    static let chassis = Color(red: 0.043, green: 0.059, blue: 0.055)       // #0B0F0E
    static let panel = Color(red: 0.075, green: 0.102, blue: 0.094)         // #131A18
    static let bezel = Color(red: 0.14, green: 0.19, blue: 0.17)
    static let phosphorGreen = Color(red: 0.224, green: 1.0, blue: 0.078)   // #39FF14
    static let amber = Color(red: 1.0, green: 0.69, blue: 0.0)              // #FFB000
    static let hotRed = Color(red: 1.0, green: 0.22, blue: 0.22)
    static let lcdBackground = Color(red: 0.02, green: 0.07, blue: 0.035)

    static func accent(for mode: UIThemeMode) -> Color {
        mode == .acid90s ? phosphorGreen : .accentColor
    }

    static func surface(for mode: UIThemeMode) -> Color {
        mode == .acid90s ? panel : Color(nsColor: .controlBackgroundColor)
    }

    static func background(for mode: UIThemeMode) -> Color {
        mode == .acid90s ? chassis : Color(nsColor: .windowBackgroundColor)
    }
}
