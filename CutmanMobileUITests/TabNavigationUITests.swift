import XCTest

/// Launches the app, finds the four tabs, opens each one and keeps a
/// screenshot of every screen in the test results.
@MainActor
final class TabNavigationUITests: XCTestCase {
    private struct ExpectedTab {
        let tabIdentifier: String
        let label: String
        let screenIdentifier: String
        let name: String
    }

    // Kept apart from AppTab on purpose: the UI test checks what the user sees.
    private let expectedTabs = [
        ExpectedTab(tabIdentifier: "tab.videos", label: "Video", screenIdentifier: "screen.videos", name: "video"),
        ExpectedTab(
            tabIdentifier: "tab.transfers", label: "Trasferimenti", screenIdentifier: "screen.transfers",
            name: "trasferimenti"),
        ExpectedTab(
            tabIdentifier: "tab.connection", label: "Connessione", screenIdentifier: "screen.connection",
            name: "connessione"),
        ExpectedTab(
            tabIdentifier: "tab.settings", label: "Impostazioni", screenIdentifier: "screen.settings",
            name: "impostazioni"),
    ]

    func testFourTabsOpenTheirScreens() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let tabBar = app.tabBars.firstMatch
        guard tabBar.waitForExistence(timeout: 60) else {
            attachHierarchy(of: app)
            XCTFail("Tab bar not found")
            return
        }
        XCTAssertEqual(tabBar.buttons.count, expectedTabs.count, "Unexpected number of tabs")

        for tab in expectedTabs {
            let button = tabBar.buttons[tab.tabIdentifier]
            guard button.waitForExistence(timeout: 10) else {
                attachHierarchy(of: app)
                XCTFail("Tab \(tab.tabIdentifier) not found")
                return
            }
            XCTAssertEqual(button.label, tab.label)

            button.tap()

            XCTAssertTrue(
                app.staticTexts[tab.screenIdentifier].waitForExistence(timeout: 10),
                "Screen \(tab.screenIdentifier) not shown after tapping \(tab.label)")
            XCTAssertTrue(button.isSelected, "Tab \(tab.label) not selected after the tap")
            XCTAssertTrue(app.navigationBars[tab.label].exists, "Title \(tab.label) missing")

            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "tab-\(tab.name)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
    }

    private func attachHierarchy(of app: XCUIApplication) {
        print(app.debugDescription)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "accessibility-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }
}
