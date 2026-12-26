import XCTest

/// «Proporzioni» (T16.43). The false camera feels how the simulator is held
/// (`-cutmanHold`), and has a picture of its own.
@MainActor
final class ShapeUITests: CutmanUITestCase {
    /// S2, S11, S12: from the page to the camera, upright.
    func testTheShapesUpright() throws {
        continueAfterFailure = false
        let app = launch("cameraReady", ["-cutmanHold", "YES"])
        waitForCamera(app)
        let format = app.buttons["camera.format"], bar = format.frame
        XCTAssertEqual(format.label, "Formato, 4K, 30 fps")
        openThePage(app)
        let auto = app.buttons["shape.auto"]
        XCTAssertTrue(auto.isSelected)
        let note = app.staticTexts["format.shape.note"]
        keepScreen("proporzioni-auto")
        for (shape, words) in [("4:5", "Instagram"), ("1:1", "Quadrato"), ("9:16", "verticale")] {
            let tile = app.buttons["shape.\(shape)"]
            tile.tap()
            waitFor("isSelected == true", tile)
            waitFor("label CONTAINS '\(words)'", note)
            waitFor("label CONTAINS '4K 30 · \(shape) · HEVC'", element(app, "settings.minutes"))
            if shape == "4:5" { keepScreen("proporzioni-4-5") }
            app.buttons["sheet.close"].tap()
            waitFor("exists == false", app.buttons["sheet.close"])
            XCTAssertEqual(format.label, "Formato, \(shape), 4K, 30 fps")
            XCTAssertEqual(format.frame.maxX, bar.maxX, accuracy: 1)
            XCTAssertEqual(format.frame.minY, bar.minY, accuracy: 1, "the bars stay where they are")
            keepScreen("camera-\(shape.replacingOccurrences(of: ":", with: "-"))")
            openThePage(app)
        }
        app.buttons["shape.16:9"].tap()
        let hint = element(app, "camera.turn"), window = app.windows.firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 10))
        XCTAssertEqual(hint.label, "Gira il telefono: adesso è 16:9")
        XCTAssertFalse(app.buttons["sheet.close"].exists)
        wait(until: { window.frame.width > window.frame.height }, "the screen turns by itself")
        Thread.sleep(forTimeInterval: 1)
        keepScreen("camera-16-9-da-girare")
        let back = app.buttons["camera.autoShape"], record = app.buttons["camera.record"]
        XCTAssertFalse(back.frame.intersects(app.buttons["camera.tool.lut"].frame))
        XCTAssertFalse(back.frame.intersects(record.frame))
        back.tap()
        waitFor("exists == false", hint)
        wait(until: { window.frame.width < window.frame.height }, "upright again")
        XCTAssertEqual(format.label, "Formato, 4K, 30 fps")
        keepScreen("camera-tornata-auto")
        // Again, and this time the phone is turned.
        openThePage(app)
        app.buttons["shape.16:9"].tap()
        XCTAssertTrue(hint.waitForExistence(timeout: 10))
        XCUIDevice.shared.orientation = .landscapeLeft
        waitFor("exists == false", hint)
        XCTAssertFalse(back.exists)
        keepScreen("camera-16-9")
        record.tap()
        waitFor("label == 'Ferma'", record)
        record.tap()
        XCTAssertTrue(element(app, "camera.notice").waitForExistence(timeout: 20))
    }

    /// S13 and the same shapes lying down.
    func testTheShapesLyingDown() throws {
        continueAfterFailure = false
        let app = launch("cameraReady", landscape: true, ["-cutmanHold", "YES"])
        waitForCamera(app)
        for shape in ["4:5", "1:1"] {
            open("settings", app)
            let tile = app.buttons["shape.\(shape)"]
            XCTAssertTrue(tile.waitForExistence(timeout: 10))
            scroll(app, to: tile)
            touch(tile)
            waitFor("isSelected == true", tile)
            keepScreen("proporzioni-\(shape.replacingOccurrences(of: ":", with: "-"))-land")
            touch(app.buttons["sheet.close"])
            waitFor("exists == false", app.buttons["sheet.close"])
            keepScreen("camera-\(shape.replacingOccurrences(of: ":", with: "-"))-land")
        }
        // 9:16 is for a phone upright: here it is the one to turn.
        open("settings", app)
        let tall = app.buttons["shape.9:16"]
        scroll(app, to: tall)
        touch(tall)
        XCTAssertTrue(element(app, "camera.turn").waitForExistence(timeout: 10))
        let window = app.windows.firstMatch
        wait(until: { window.frame.width < window.frame.height }, "upright by itself")
        Thread.sleep(forTimeInterval: 1)
        keepScreen("camera-9-16-da-girare")
        XCTAssertTrue(app.buttons["camera.autoShape"].isHittable)
    }

    /// The longest texts.
    func testInEnglish() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let app = launch("cameraReady", landscape: landscape, language: "en", ["-cutmanHold", "YES"])
            waitForCamera(app)
            openThePage(app)
            let tile = app.buttons["shape.4:5"]
            if landscape { scroll(app, to: tile) }
            touch(tile)
            waitFor("isSelected == true", tile)
            keepScreen("proporzioni-en\(landscape ? "-land" : "")")
        }
    }

    /// The picture goes through the layer of the real camera: cut as well.
    func testTheLayerIsCut() throws {
        continueAfterFailure = false
        let app = launch("cameraReady", ["-cutmanHold", "YES", "-cutmanLayer", "YES"])
        waitForCamera(app)
        openThePage(app)
        app.buttons["shape.1:1"].tap()
        waitFor("isSelected == true", app.buttons["shape.1:1"])
        app.buttons["sheet.close"].tap()
        waitFor("exists == false", app.buttons["sheet.close"])
        Thread.sleep(forTimeInterval: 1)
        keepScreen("camera-1-1-strato")
        app.buttons["camera.clean"].tap()
        XCTAssertTrue(element(app, "camera.showControls").waitForExistence(timeout: 5))
        keepScreen("camera-1-1-libero")
    }

    private func openThePage(_ app: XCUIApplication) {
        open("settings", app)
        let tile = app.buttons["settings.format"]
        if !element(app, "settings.page.format").waitForExistence(timeout: 1) { tile.tap() }
        XCTAssertTrue(app.buttons["shape.auto"].waitForExistence(timeout: 10))
    }

    /// Lying down `isHittable` is not to be trusted: the frames are.
    private func scroll(_ app: XCUIApplication, to tile: XCUIElement) {
        let bar = element(app, "settings.minutes")
        let finger = app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.72))
        // Only as far as it takes, and held at the end: a page let go runs on.
        for _ in 0..<4 where tile.frame.maxY > bar.frame.minY - 16 {
            let way = min(tile.frame.maxY - bar.frame.minY + 40, 180)
            finger.press(
                forDuration: 0.05, thenDragTo: finger.withOffset(CGVector(dx: 0, dy: -way)), withVelocity: .slow,
                thenHoldForDuration: 0.3)
        }
        XCTAssertLessThanOrEqual(tile.frame.maxY, bar.frame.minY)
        XCTAssertGreaterThan(tile.frame.minY, 66, "under the title")
    }

    private func touch(_ tile: XCUIElement) {
        tile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func wait(until condition: () -> Bool, _ what: String) {
        for _ in 0..<100 where !condition() { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertTrue(condition(), what)
    }

    /// The whole screen: lying down XCTest cuts the picture of the app.
    private func keepScreen(_ name: String) {
        let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screen.name = name
        screen.lifetime = .keepAlways
        add(screen)
    }
}
