import XCTest

/// Launches the app, finds the four tabs, opens each one and keeps a
/// screenshot of every screen in the test results.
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
            let button = tabBar.buttons[tab.label]
            guard button.waitForExistence(timeout: 10) else {
                attachHierarchy(of: app)
                XCTFail("Tab \(tab.label) not found")
                return
            }

            button.tap()

            XCTAssertTrue(
                app.staticTexts[tab.screenIdentifier].waitForExistence(timeout: 10),
                "Screen \(tab.screenIdentifier) not shown after tapping \(tab.label)")
            XCTAssertTrue(button.isSelected, "Tab \(tab.label) not selected after the tap")
            XCTAssertTrue(app.navigationBars[tab.label].exists, "Title \(tab.label) missing")

            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = tab.screenshotName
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
