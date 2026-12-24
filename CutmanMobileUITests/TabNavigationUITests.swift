import XCTest

/// Launches the app on the «never paired» fixture (in memory: no Keychain,
/// no network), opens the five tabs, then walks the first screen a new
/// videomaker sees: «Connessione» and the scanner.
///
/// Tabs are found by their label: on iOS 26 an accessibility identifier set
/// inside SwiftUI's `.tabItem` does not reach the tab bar button. Each screen
/// is then checked through its own identifier.
@MainActor
final class TabNavigationUITests: XCTestCase {
    private struct ExpectedTab {
        let label: String
        let screenIdentifier: String
        let screenshotName: String
    }

    // Kept apart from AppTab on purpose: the UI test checks what the user sees.
    private let expectedTabs = [
        ExpectedTab(label: "Camera", screenIdentifier: "screen.camera", screenshotName: "tab-camera"),
        ExpectedTab(label: "Video", screenIdentifier: "screen.videos", screenshotName: "tab-video"),
        ExpectedTab(
            label: "Trasferimenti", screenIdentifier: "screen.transfers", screenshotName: "tab-trasferimenti"),
        ExpectedTab(
            label: "Connessione", screenIdentifier: "screen.connection", screenshotName: "tab-connessione"),
        ExpectedTab(
            label: "Impostazioni", screenIdentifier: "screen.settings", screenshotName: "tab-impostazioni"),
    ]

    private func launch(_ fixture: String, landscape: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-cutmanFixture", fixture]
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    func testFiveTabsOpenTheirScreens() throws {
        try openEveryTab(of: launch("notPaired"))
    }

    /// T16.18.E: in landscape the camera hides the tab bar, and its arrow
    /// goes to «Video».
    func testFiveTabsInLandscape() throws {
        let app = launch("paired", landscape: true)
        XCTAssertTrue(element(app, "screen.connection").waitForExistence(timeout: 60))
        try openEveryTab(of: app, suffix: "-orizzontale")
    }

    private func openEveryTab(of app: XCUIApplication, suffix: String = "") throws {
        continueAfterFailure = false
        let tabBar = app.tabBars.firstMatch
        guard tabBar.waitForExistence(timeout: 60) else {
            attachHierarchy(of: app)
            XCTFail("Tab bar not found")
            return
        }
        XCTAssertEqual(tabBar.buttons.count, expectedTabs.count, "Unexpected number of tabs")

        for tab in expectedTabs {
            let button = tabBar.buttons[tab.label]
            guard button.waitForExistence(timeout: 10) else {
                attachHierarchy(of: app)
                XCTFail("Tab \(tab.label) not found")
                return
            }

            button.tap()

            guard element(app, tab.screenIdentifier).waitForExistence(timeout: 10) else {
                attachHierarchy(of: app)
                XCTFail("Screen \(tab.screenIdentifier) not shown after tapping \(tab.label)")
                return
            }
            if tab.label == "Camera", !suffix.isEmpty {
                keepScreenshot(of: app, named: tab.screenshotName + suffix)
                let back = app.buttons["camera.back"]
                XCTAssertTrue(back.waitForExistence(timeout: 10) && back.isHittable, "No way out of the camera")
                back.tap()
                XCTAssertTrue(element(app, "screen.videos").waitForExistence(timeout: 10))
                continue
            }
            XCTAssertTrue(button.isSelected, "Tab \(tab.label) not selected after the tap")
            if tab.label != "Camera" {
                // The camera takes the whole screen: it has no title.
                XCTAssertTrue(app.navigationBars[tab.label].exists, "Title \(tab.label) missing")
            }
            keepScreenshot(of: app, named: tab.screenshotName + suffix)
        }
    }

    /// N4, first and second phone: the explanation, «Inquadra il QR», the
    /// scanner, «Annulla».
    func testNotPairedConnectionOpensTheScanner() throws {
        continueAfterFailure = false
        let app = launch("notPaired")

        guard element(app, "screen.connection").waitForExistence(timeout: 60) else {
            attachHierarchy(of: app)
            XCTFail("The app did not open on Connessione")
            return
        }
        XCTAssertTrue(app.tabBars.buttons["Connessione"].isSelected, "Connessione is not the open tab")
        XCTAssertTrue(element(app, "Stato: Nessuna regia").exists, "Pill «Nessuna regia» missing")
        XCTAssertTrue(app.staticTexts["Collega questo telefono alla regia"].exists)

        let scan = app.buttons["Inquadra il QR"]
        XCTAssertTrue(scan.exists && scan.isHittable, "«Inquadra il QR» missing")
        keepScreenshot(of: app, named: "connessione-non-collegato")
        scan.tap()

        guard element(app, "screen.scanner").waitForExistence(timeout: 10) else {
            attachHierarchy(of: app)
            XCTFail("Scanner not shown")
            return
        }
        XCTAssertTrue(app.staticTexts["Inquadra il QR sullo schermo della regia"].exists)
        keepScreenshot(of: app, named: "scanner")
        // T16.18.E: it turns with the phone, and the way out stays.
        XCUIDevice.shared.orientation = .landscapeLeft
        let screen = app.windows.firstMatch
        let turned = expectation(
            for: NSPredicate { _, _ in screen.frame.width > screen.frame.height }, evaluatedWith: nil)
        wait(for: [turned], timeout: 10)
        XCTAssertTrue(app.buttons["Annulla"].isHittable, "«Annulla» missing in landscape")
        keepScreenshot(of: app, named: "scanner-orizzontale")

        app.buttons["Annulla"].tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element(app, "screen.scanner"))
        wait(for: [gone], timeout: 10)
        XCTAssertTrue(
            element(app, "screen.connection").waitForExistence(timeout: 10), "Annulla did not close the scanner")
    }

    /// T16.18.E: record, stop, and the answer on the screen; the settings
    /// closed meanwhile. The camera is the fixture's.
    func testCameraRecordsAndSaysSo() throws {
        continueAfterFailure = false
        let app = launch("cameraReady")
        let record = app.buttons["camera.record"]
        XCTAssertTrue(record.waitForExistence(timeout: 60))
        let ready = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: record)
        wait(for: [ready], timeout: 20)
        XCTAssertEqual(record.label, "Registra")
        let place = record.frame
        record.tap()

        let running = expectation(for: NSPredicate(format: "label == 'Ferma'"), evaluatedWith: record)
        wait(for: [running], timeout: 10)
        XCTAssertFalse(app.buttons["camera.settings"].isEnabled)
        XCTAssertFalse(app.buttons["camera.format"].isEnabled)
        let hidden = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.tabBars.firstMatch)
        wait(for: [hidden], timeout: 10)
        XCTAssertEqual(record.frame.midY, place.midY, accuracy: 0.5, "the button moved")
        keepScreenshot(of: app, named: "camera-registra")
        record.tap()

        let notice = element(app, "camera.notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 20), "No answer after the stop")
        XCTAssertTrue(notice.label.contains("Video salvato"), notice.label)
        keepScreenshot(of: app, named: "camera-salvato")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(record.frame.midY, place.midY, accuracy: 0.5, "the button moved back")
    }

    /// Hot phone: the transfers, opened over a running recording, say why
    /// nothing moves; closed, it is still recording.
    func testTransfersSayThePhoneIsHot() throws {
        continueAfterFailure = false
        let app = launch("cameraHeat")
        let record = app.buttons["camera.record"]
        XCTAssertTrue(record.waitForExistence(timeout: 60))
        let running = expectation(for: NSPredicate(format: "label == 'Ferma'"), evaluatedWith: record)
        wait(for: [running], timeout: 20)
        XCTAssertTrue(element(app, "camera.notice").waitForExistence(timeout: 20))
        app.buttons["camera.transfers"].tap()
        let card = app.staticTexts["Invio in pausa: il telefono è caldo. Riprende da solo quando si raffredda."]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        keepScreenshot(of: app, named: "trasferimenti-caldo")
        app.buttons["Chiudi"].tap()
        let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: card)
        wait(for: [closed], timeout: 10)
        XCTAssertEqual(record.label, "Ferma")
    }

    /// Without the Photos permission: said where it can be changed, and the
    /// movies that wait for a copy go only after a yes.
    func testMoviesWithoutACopyAreFreedAfterAYes() throws {
        continueAfterFailure = false
        let app = launch("cameraNoPhotos")
        XCTAssertTrue(element(app, "screen.cameraSettings").waitForExistence(timeout: 60))
        app.swipeUp()
        let free = app.buttons["camera.free"]
        XCTAssertTrue(free.waitForExistence(timeout: 10))
        XCTAssertTrue(free.label.contains("3 video"), free.label)
        XCTAssertTrue(app.buttons["Apri Impostazioni"].exists)
        keepScreenshot(of: app, named: "copia-senza-permesso")
        let copy = app.switches.firstMatch
        copy.switches.firstMatch.tap()
        let yes = app.buttons["Cancella dal telefono"]
        XCTAssertTrue(yes.waitForExistence(timeout: 10), "turning the copy off asks about the three")
        XCTAssertTrue(app.staticTexts["Cancellare 3 video dal telefono?"].exists)
        keepScreenshot(of: app, named: "copia-conferma")
        yes.tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: free)
        wait(for: [gone], timeout: 10)
        XCTAssertTrue(app.staticTexts["3 video cancellati dal telefono."].waitForExistence(timeout: 5))
        keepScreenshot(of: app, named: "copia-liberati")
    }

    /// The same page from «Impostazioni».
    func testCameraSettingsFromTheSettingsTab() throws {
        continueAfterFailure = false
        let app = launch("settings")
        let row = app.buttons["settings.camera"]
        XCTAssertTrue(row.waitForExistence(timeout: 60))
        row.tap()
        XCTAssertTrue(element(app, "screen.cameraSettings").waitForExistence(timeout: 10))
        let hd = app.buttons["Risoluzione 1080p"]
        XCTAssertTrue(hd.waitForExistence(timeout: 20))
        hd.tap()
        let chosen = expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: hd)
        wait(for: [chosen], timeout: 10)
        keepScreenshot(of: app, named: "impostazioni-camera")
    }

    private func keepScreenshot(of app: XCUIApplication, named name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func attachHierarchy(of app: XCUIApplication) {
        print(app.debugDescription)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "accessibility-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }
}
