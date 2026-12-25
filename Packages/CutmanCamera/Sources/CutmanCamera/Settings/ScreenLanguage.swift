import Foundation

/// The language the texts are in. The catalog is in the app
/// (scripts/check-texts.py): without it, in `swift test`, they are Italian. The
/// same as in CutmanAppModel, which this package does not know.
enum ScreenLanguage {
    // not translated: the value of the catalog
    static var isItalian: Bool { String(localized: "screen.language", defaultValue: "it") == "it" }

    /// «45 %» in Italian, «45%» in English.
    static func percent(_ whole: String) -> String { isItalian ? "\(whole) %" : "\(whole)%" }
}
