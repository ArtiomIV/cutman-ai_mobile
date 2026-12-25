import XCTest

/// The language of iOS decides: these launch in another one than the tests'.
@MainActor
final class LanguageUITests: CutmanUITestCase {
    func testAnEnglishPhoneReadsEnglish() throws {
        try assertWords(language: "en", record: "Record", connections: "Connections", autoSend: "Auto-send", close: "Close")
    }

    func testAFrenchPhoneReadsEnglish() throws {
        try assertWords(language: "fr", record: "Record", connections: "Connections", autoSend: "Auto-send", close: "Close")
    }

    /// Also with a region that is not Italy.
    func testAnItalianPhoneReadsItalian() throws {
        try assertWords(
            language: "it", region: "CH", record: "Registra", connections: "Connessioni", autoSend: "Invio automatico",
            close: "Chiudi")
    }

    /// The app's own words, and those of two packages in the state of the regia.
    private func assertWords(
        language: String, region: String? = nil, record: String, connections: String, autoSend: String, close: String
    ) throws {
        continueAfterFailure = false
        let app = launch("cameraReady", language: language, region: region)
        waitForCamera(app)
        XCTAssertEqual(app.buttons["camera.record"].label, record)
        open("connections", app)
        XCTAssertTrue(app.staticTexts[connections].firstMatch.exists, connections)
        let toggle = app.switches["connection.autoSend"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertTrue(toggle.label.hasPrefix(autoSend), toggle.label)
        keepScreenshot(of: app, named: "connections-\(language)")
        app.buttons[close].firstMatch.tap()
        waitFor("exists == false", element(app, "screen.connections"))
    }
}
