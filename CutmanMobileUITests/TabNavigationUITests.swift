import XCTest

/// Launches the app on the «never paired» fixture (in memory: no Keychain,
/// no network), opens the four tabs, then walks the first screen a new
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
        ExpectedTab(label: "Video", screenIdentifier: "screen.videos", screenshotName: "tab-video"),
        ExpectedTab(
            label: "Trasferimenti", screenIdentifier: "screen.transfers", screenshotName: "tab-trasferimenti"),
        ExpectedTab(
            label: "Connessione", screenIdentifier: "screen.connection", screenshotName: "tab-connessione"),
        ExpectedTab(
            label: "Impostazioni", screenIdentifier: "screen.settings", screenshotName: "tab-impostazioni"),
    ]

    private func launch(_ fixture: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-cutmanFixture", fixture]
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    func testFourTabsOpenTheirScreens() throws {
        continueAfterFailure = false
        let app = launch("notPaired")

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
            XCTAssertTrue(button.isSelected, "Tab \(tab.label) not selected after the tap")
            XCTAssertTrue(app.navigationBars[tab.label].exists, "Title \(tab.label) missing")
            keepScreenshot(of: app, named: tab.screenshotName)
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
        XCTAssertTrue(app.tabBars.buttons["Connessione"].isSelected, "Connessione is not the first tab")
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

        app.buttons["Annulla"].tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element(app, "screen.scanner"))
        wait(for: [gone], timeout: 10)
        XCTAssertTrue(
            element(app, "screen.connection").waitForExistence(timeout: 10), "Annulla did not close the scanner")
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
