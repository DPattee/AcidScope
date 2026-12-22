import Foundation

/// Converts display names for presets and playlists into deterministic, lowercase ASCII slugs
/// safe for REST URL path segments and CLI arguments without quoting or percent-encoding.
public enum AcidScopeSlug: Sendable {
    private static let transliterations: [Character: String] = [
        "ß": "ss",
        "ẞ": "ss",
        "æ": "ae",
        "Æ": "ae",
        "œ": "oe",
        "Œ": "oe",
        "ø": "o",
        "Ø": "o",
        "đ": "d",
        "Đ": "d",
        "ł": "l",
        "Ł": "l",
        "þ": "th",
        "Þ": "th"
    ]

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    /// Returns a normalized slug matching `^[a-z0-9]+(?:-[a-z0-9]+)*$`, or `nil` if no ASCII
    /// alphanumeric characters remain after transliteration and folding.
    public static func normalize(_ raw: String) -> String? {
        var prepared = ""
        prepared.reserveCapacity(raw.count)

        for char in raw {
            if let mapped = transliterations[char] {
                prepared.append(mapped)
            } else if char == "'" || char == "\u{2018}" || char == "\u{2019}" {
                continue
            } else {
                prepared.append(char)
            }
        }

        let folded = prepared
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: posixLocale)
            .lowercased()

        var result = ""
        result.reserveCapacity(folded.utf8.count)
        var pendingSeparator = false

        for scalar in folded.unicodeScalars {
            let value = scalar.value
            let isLowerASCII = value >= 0x61 && value <= 0x7A
            let isDigitASCII = value >= 0x30 && value <= 0x39
            if isLowerASCII || isDigitASCII {
                if pendingSeparator && !result.isEmpty {
                    result.append("-")
                }
                result.unicodeScalars.append(scalar)
                pendingSeparator = false
            } else if !result.isEmpty {
                pendingSeparator = true
            }
        }

        return result.isEmpty ? nil : result
    }

    /// Converts a display name into a guaranteed non-empty REST/CLI-safe slug, using `fallback`
    /// (or `"item"` if both normalize to empty) when the display name has no ASCII alphanumerics.
    public static func make(from displayName: String, fallback: String = "item") -> String {
        normalize(displayName) ?? normalize(fallback) ?? "item"
    }

    /// Returns a slug unique within `existing`, appending `-2`, `-3`, ... on collision.
    public static func unique(base: String, existing: Set<String>) -> String {
        let normalizedBase = make(from: base)
        if !existing.contains(normalizedBase) {
            return normalizedBase
        }
        var suffix = 2
        while existing.contains("\(normalizedBase)-\(suffix)") {
            suffix += 1
        }
        return "\(normalizedBase)-\(suffix)"
    }

    /// Returns `true` iff `value` matches `^[a-z0-9]+(?:-[a-z0-9]+)*$`.
    public static func isValid(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        var previousWasHyphen = true
        for byte in value.utf8 {
            let isLowerASCII = byte >= 0x61 && byte <= 0x7A
            let isDigitASCII = byte >= 0x30 && byte <= 0x39
            if isLowerASCII || isDigitASCII {
                previousWasHyphen = false
            } else if byte == 0x2D {
                if previousWasHyphen { return false }
                previousWasHyphen = true
            } else {
                return false
            }
        }
        return !previousWasHyphen
    }
}
