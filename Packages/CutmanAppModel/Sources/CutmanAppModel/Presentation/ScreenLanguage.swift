import Foundation

/// The language the texts are in: the one iOS chose for the app. The catalog
/// is in the app (scripts/check-texts.py): without it, in `swift test`, a text
/// is its key, the Italian one.
public enum ScreenLanguage: Sendable, CaseIterable {
    case italian, english

    public static var current: ScreenLanguage {
        // not translated: the value of the catalog
        String(localized: "screen.language", defaultValue: "it") == "it" ? .italian : .english
    }
}
