import Foundation
import Observation
import SwiftUI

enum RemoteThemeMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case jazz
    case outrun
    case nativeiOS

    var id: String { rawValue }

    var title: String {
        switch self {
        case .jazz: return "Jazz"
        case .outrun: return "Outrun"
        case .nativeiOS: return "Native iOS"
        }
    }
}

enum RemoteAppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case dark
    case light
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .system: return "System"
        }
    }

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

enum PreviewRefreshRate: Double, CaseIterable, Identifiable, Codable, Sendable {
    case halfHz = 0.5
    case oneHz = 1.0
    case twoHz = 2.0

    var id: Double { rawValue }

    var title: String {
        switch self {
        case .halfHz: return "0.5 fps (Battery)"
        case .oneHz: return "1 fps"
        case .twoHz: return "2 fps"
        }
    }

    var intervalSeconds: TimeInterval {
        1.0 / rawValue
    }
}

@MainActor
@Observable
final class RemoteSettingsStore {
    private enum Keys {
        static let hapticsEnabled = "acidscope.ios.settings.hapticsEnabled"
        static let previewEnabled = "acidscope.ios.settings.previewEnabled"
        static let previewRefreshRate = "acidscope.ios.settings.previewRefreshRate"
        static let themeMode = "acidscope.ios.settings.themeMode"
        static let appearanceMode = "acidscope.ios.settings.appearanceMode"
    }

    private let defaults: UserDefaults

    var hapticsEnabled: Bool {
        didSet { defaults.set(hapticsEnabled, forKey: Keys.hapticsEnabled) }
    }

    var previewEnabled: Bool {
        didSet { defaults.set(previewEnabled, forKey: Keys.previewEnabled) }
    }

    var previewRefreshRate: PreviewRefreshRate {
        didSet { defaults.set(previewRefreshRate.rawValue, forKey: Keys.previewRefreshRate) }
    }

    var themeMode: RemoteThemeMode {
        didSet { defaults.set(themeMode.rawValue, forKey: Keys.themeMode) }
    }

    var appearanceMode: RemoteAppearanceMode {
        didSet { defaults.set(appearanceMode.rawValue, forKey: Keys.appearanceMode) }
    }

    init(userDefaults: UserDefaults = .standard) {
        self.defaults = userDefaults

        if userDefaults.object(forKey: Keys.hapticsEnabled) != nil {
            self.hapticsEnabled = userDefaults.bool(forKey: Keys.hapticsEnabled)
        } else {
            self.hapticsEnabled = true
        }

        if userDefaults.object(forKey: Keys.previewEnabled) != nil {
            self.previewEnabled = userDefaults.bool(forKey: Keys.previewEnabled)
        } else {
            self.previewEnabled = true
        }

        if userDefaults.object(forKey: Keys.previewRefreshRate) != nil,
           let rate = PreviewRefreshRate(rawValue: userDefaults.double(forKey: Keys.previewRefreshRate)) {
            self.previewRefreshRate = rate
        } else {
            self.previewRefreshRate = .oneHz
        }

        if let rawTheme = userDefaults.string(forKey: Keys.themeMode),
           let theme = RemoteThemeMode(rawValue: rawTheme) {
            self.themeMode = theme
        } else {
            self.themeMode = .jazz
        }

        if let rawAppearance = userDefaults.string(forKey: Keys.appearanceMode),
           let appearance = RemoteAppearanceMode(rawValue: rawAppearance) {
            self.appearanceMode = appearance
        } else {
            self.appearanceMode = .dark
        }
    }
}
