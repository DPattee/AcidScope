import AcidScopeControl
import XCTest

final class ThemeModeTests: XCTestCase {
    func testThemeModesContainOnlyJazzOutrunAndNativeMac() {
        XCTAssertEqual(UIThemeMode.allCases, [.jazz, .outrun, .nativeMac])
    }

    func testThemeModesHaveUniqueRawValuesAndNonEmptyLabels() {
        let all = UIThemeMode.allCases
        XCTAssertEqual(Set(all.map(\.rawValue)).count, all.count)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        for mode in all {
            XCTAssertFalse(mode.rawValue.isEmpty)
            XCTAssertFalse(mode.label.isEmpty)
            XCTAssertFalse(mode.shortLabel.isEmpty)
            XCTAssertFalse(mode.eraSubtitle.isEmpty)
            XCTAssertEqual(UIThemeMode(rawValue: mode.rawValue), mode)
        }
    }

    func testAppearanceModesIncludeDarkLightAndSystem() {
        let expected: [UIAppearanceMode] = [.dark, .light, .system]
        XCTAssertEqual(UIAppearanceMode.allCases, expected)
        XCTAssertEqual(Set(expected.map(\.id)).count, expected.count)
        for mode in expected {
            XCTAssertFalse(mode.label.isEmpty)
            XCTAssertEqual(UIAppearanceMode(rawValue: mode.rawValue), mode)
        }
    }
}
