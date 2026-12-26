import XCTest

/// What the UI tests share. Every one launches a fixture: in memory, with no
/// Keychain, no network and a false camera.
@MainActor
class CutmanUITestCase: XCTestCase {
    /// The simulator can lose the end of the first touch made after it started:
    /// its touch service sets itself up twice at that moment, and the finger
    /// that went down never comes up (T16.39: iOS then cancels the touch, as it
    /// should). So the first touch of a run is for the home screen, before any
    /// test: a tap that is lost in the app still fails its test.
    private static var isTouchReady = false

    override func setUp() async throws {
        await MainActor.run {
            guard !Self.isTouchReady else { return }
            Self.isTouchReady = true
            // The empty top of the screen: nothing answers there.
            XCUIApplication(bundleIdentifier: "com.apple.springboard")
                .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01)).tap()
        }
    }

    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    /// The camera is on, and «Registra» answers.
    func waitForCamera(_ app: XCUIApplication) {
        let record = app.buttons["camera.record"]
        XCTAssertTrue(record.waitForExistence(timeout: 60))
        waitFor("isEnabled == true", record, 20)
    }

    /// A button of the camera opens its sheet.
    func open(_ sheet: String, _ app: XCUIApplication) {
        let button = app.buttons["camera.\(sheet)"]
        XCTAssertTrue(button.waitForExistence(timeout: 60), sheet)
        button.tap()
        XCTAssertTrue(element(app, "screen.\(sheet)").waitForExistence(timeout: 10), sheet)
    }

    /// In Italian, whatever the simulator speaks: the tests read the texts.
    func launch(
        _ fixture: String, landscape: Bool = false, language: String = "it", region: String? = nil, _ more: [String] = []
    ) -> XCUIApplication {
        let app = XCUIApplication()
        let locale = "\(language)_\(region ?? ["it": "IT", "fr": "FR"][language] ?? "US")"
        app.launchArguments =
            ["-cutmanFixture", fixture, "-AppleLanguages", "(\(language))", "-AppleLocale", locale] + more
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        app.launch()
        return app
    }

    func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    func waitFor(_ format: String, _ element: XCUIElement, _ seconds: Double = 10) {
        wait(for: [expectation(for: NSPredicate(format: format), evaluatedWith: element)], timeout: seconds)
    }

    func waitFor(_ format: String, all query: XCUIElementQuery, _ seconds: Double = 10) {
        wait(for: [expectation(for: NSPredicate(format: format), evaluatedWith: query)], timeout: seconds)
    }

    /// Lying down XCTest takes what is on the right for out of sight: it does
    /// not swipe it, and `isHittable` is false. So the finger goes to a point
    /// of the app, and the tests look at the frames.
    func scrollThePage(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.72)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.45)))
    }

    func turn(_ app: XCUIApplication, _ to: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = to
        let window = app.windows.firstMatch
        for _ in 0..<50 where (window.frame.width > window.frame.height) != to.isLandscape {
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// The pixels inside the slot, not what the hierarchy says of it: the ring
    /// of the false camera has light and dark ones.
    func assertPicture(in app: XCUIApplication, named name: String) {
        let slot = element(app, "camera.slot")
        XCTAssertTrue(slot.waitForExistence(timeout: 20), name)
        var bright = 0.0
        for _ in 0..<20 {
            bright = brightShare(of: slot, in: app)
            if bright > 0.12 { break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screen.name = name
        screen.lifetime = .keepAlways
        add(screen)
        XCTAssertGreaterThan(bright, 0.12, "\(name): the slot is black")
    }

    func keepScreenshot(of app: XCUIApplication, named name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func attachHierarchy(of app: XCUIApplication) {
        print(app.debugDescription)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "accessibility-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }

    /// How much of `element` is not dark. Of the ring of the false camera also the
    /// upper half is, where there are only the lights, the crowd and the boxers.
    private func brightShare(of element: XCUIElement, in app: XCUIApplication) -> Double {
        guard let image = element.screenshot().image.cgImage else { return 0 }
        let side = 40
        var pixels = [UInt8](repeating: 0, count: side * side)
        guard
            let context = CGContext(
                data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return 0 }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return Double(pixels.filter { $0 > 60 }.count) / Double(pixels.count)
    }
}
