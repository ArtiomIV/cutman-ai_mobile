import CutmanAppModel
import CutmanCamera
import CutmanProtocol
import Foundation
import Testing

@testable import CutmanMobile

/// The app speaks the language of iOS: Italian, or English for any other. The
/// tests run in Italian (scripts/mac-test.sh); the English texts are read here
/// from their own table, and by `LanguageUITests` on the screens.
@Suite("Language")
struct LanguageTests {
    private static let english = Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))
    private static let italian = Bundle.main.path(forResource: "it", ofType: "lproj").flatMap(Bundle.init(path:))

    /// Without an `it.lproj` an Italian phone would get English.
    @Test("both languages are in the app, and English is for all the others")
    func bothAreThere() {
        #expect(Set(Bundle.main.localizations).isSuperset(of: ["it", "en"]))
        #expect(Bundle.main.developmentLocalization == "en")
        #expect(Self.italian != nil && Self.english != nil)
    }

    @Test("the texts are the Italian ones here, as the other tests expect")
    func italianHere() {
        #expect(Bundle.main.preferredLocalizations.first == "it")
        #expect(ScreenLanguage.current == .italian)
        #expect(String(localized: "Ferma") == "Ferma")
    }

    @Test("English from the same table")
    func inEnglish() throws {
        let english = try #require(Self.english)
        #expect(english.localizedString(forKey: "Ferma", value: nil, table: nil) == "Stop")
        #expect(english.localizedString(forKey: "screen.language", value: nil, table: nil) == "en")
        let name = "Sala"
        #expect(String(localized: "LUT «\(name)» in uso", bundle: english) == "LUT “Sala” in use")
    }

    /// The regia writes in Italian: its codes are what an English phone tells.
    @Test("every code of the regia has its sentence in English too")
    func regiaCodes() throws {
        let english = try #require(Self.english)
        for entry in APIErrorCode.known {
            let sentence = try #require(entry.code.sentence)
            let other = english.localizedString(forKey: sentence, value: "", table: nil)
            #expect(!other.isEmpty && other != sentence, "\(entry.raw)")
        }
    }

    @Test("one and many, in both languages")
    func plurals() throws {
        func queued(_ count: Int, _ bundle: Bundle, _ language: String) -> String {
            String(localized: "\(count) video in coda", bundle: bundle, locale: Locale(identifier: language))
        }
        let (italian, english) = (try #require(Self.italian), try #require(Self.english))
        #expect([0, 1, 2].map { queued($0, english, "en") } == ["0 videos queued", "1 video queued", "2 videos queued"])
        #expect([0, 1, 2].map { queued($0, italian, "it") } == ["0 video in coda", "1 video in coda", "2 video in coda"])
        #expect(CameraWords.freed(1) == "1 video cancellato dal telefono.")
        #expect(CameraWords.freed(3) == "3 video cancellati dal telefono.")
    }

    @Test(
        "iOS asks for the permissions in both languages",
        arguments: [
            ("NSLocalNetworkUsageDescription", "CutManAI usa la rete locale", "CutManAI uses the local network"),
            ("NSCameraUsageDescription", "CutManAI usa la fotocamera", "CutManAI uses the camera"),
            ("NSMicrophoneUsageDescription", "CutManAI usa il microfono", "CutManAI uses the microphone"),
            ("NSPhotoLibraryUsageDescription", "CutManAI accede alla galleria", "CutManAI uses Photos"),
        ])
    func permissions(key: String, italian: String, english: String) throws {
        let shown = try #require(Bundle.main.object(forInfoDictionaryKey: key) as? String)
        #expect(shown.hasPrefix(italian))
        let other = try #require(Self.english)
        #expect(other.localizedString(forKey: key, value: nil, table: "InfoPlist").hasPrefix(english))
        // For a phone in neither: iOS takes the development language's.
        #expect((Bundle.main.infoDictionary?[key] as? String)?.hasPrefix(english) == true)
    }
}
