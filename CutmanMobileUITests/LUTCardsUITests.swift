import XCTest

/// Making and importing a LUT over the live picture.
@MainActor
final class LUTCardsUITests: CutmanUITestCase {
    /// The name is typed over the keyboard: the field must be in sight.
    func testImportedLUTWithANameThatIsTaken() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let app = launch("cameraImport", landscape: landscape)
            let name = app.textFields["card.name"]
            XCTAssertTrue(name.waitForExistence(timeout: 60))
            name.tap()
            waitFor("isHittable == true", name)
            // The simulator may keep its keyboard hidden (that of the Mac is
            // connected), and lying down gives it no place.
            let keyboard = app.keyboards.firstMatch
            if keyboard.waitForExistence(timeout: 3), keyboard.frame.minY > 0 {
                XCTAssertLessThanOrEqual(name.frame.maxY, keyboard.frame.minY, "under the keyboard")
            }
            keepScreenshot(of: app, named: landscape ? "importa-tastiera-orizzontale" : "importa-tastiera")
            name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "Caldo\n")
            app.buttons["card.done"].tap()
            let problem = element(app, "card.problem")
            waitFor("label CONTAINS 'Caldo'", problem)
            name.tap()
            name.typeText(" 2\n")
            app.buttons["card.done"].tap()
            waitFor("value == 'Caldo 2'", app.buttons["camera.tool.lut"])
            XCTAssertTrue(element(app, "camera.notice").label.contains("in uso"))
        }
    }

    /// O5, O13: from the settings to the camera, a slider, a name, saved.
    func testCreateALUT() throws {
        continueAfterFailure = false
        let app = launch("settingsLUT")
        let create = app.buttons["lut.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 60))
        for _ in 0..<4 where !create.isHittable { app.swipeUp() }
        create.tap()
        let slider = element(app, "create.contrast")
        XCTAssertTrue(slider.waitForExistence(timeout: 10))
        XCTAssertEqual(slider.value as? String, "0")
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.2, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        waitFor("value BEGINSWITH '+'", slider)
        let name = app.textFields["card.name"]
        name.tap()
        name.typeText(" sala")
        keepScreenshot(of: app, named: "crea-tastiera")
        XCTAssertTrue(name.isHittable)
        name.typeText("\n")
        app.buttons["card.done"].tap()
        waitFor("value == 'Il mio 2 sala'", app.buttons["camera.tool.lut"])
        keepScreenshot(of: app, named: "crea-in-uso")
    }

    /// The comparison shows the live picture, never a black box: from the
    /// settings, after a turn with the card open, and when the camera opens
    /// under it (back in the app, the phone turned meanwhile).
    func testTheComparisonIsNeverBlack() throws {
        continueAfterFailure = false
        let app = launch("cameraReady", ["-cutmanLayer", "YES", "-cutmanCameraDelay", "1.5"])
        waitForCamera(app)
        open("settings", app)
        openLUTsAndCreate(app)
        assertPicture(in: app, named: "crea-da-impostazioni")
        turn(app, .landscapeLeft)
        assertPicture(in: app, named: "crea-girato-land")
        turn(app, .portrait)
        assertPicture(in: app, named: "crea-raddrizzato")
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        XCUIDevice.shared.orientation = .landscapeLeft
        app.activate()
        turn(app, .landscapeLeft)
        assertPicture(in: app, named: "crea-camera-riaperta-land")
        app.buttons["card.cancel"].tap()
        open("settings", app)
        openLUTsAndCreate(app)
        assertPicture(in: app, named: "crea-da-impostazioni-land")
    }

    /// The card left the screen and came back: SwiftUI tells it by «disappear»,
    /// and says the place of the picture only once.
    func testTheComparisonComesBackAfterAnotherScreen() throws {
        continueAfterFailure = false
        let app = launch("cameraCreate", ["-cutmanLayer", "YES", "-cutmanCover", "YES"])
        XCTAssertTrue(element(app, "camera.slot").waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Tocca per uscire"].waitForExistence(timeout: 20))
        waitFor("exists == false", app.buttons["Tocca per uscire"], 20)
        assertPicture(in: app, named: "crea-dopo-un-altro-schermo")
    }

    /// The same for «Importa LUT».
    func testTheImportShowsThePicture() throws {
        continueAfterFailure = false
        let app = launch("cameraImport", ["-cutmanLayer", "YES", "-cutmanCameraDelay", "1.5"])
        assertPicture(in: app, named: "importa")
        turn(app, .landscapeLeft)
        assertPicture(in: app, named: "importa-land")
        turn(app, .portrait)
        assertPicture(in: app, named: "importa-raddrizzato")
    }

    private func openLUTsAndCreate(_ app: XCUIApplication) {
        let row = app.buttons["settings.camera"]
        if row.waitForExistence(timeout: 5) {
            for _ in 0..<4 where !row.isHittable { app.swipeUp() }
            row.tap()
        }
        let link = app.buttons["settings.lut"]
        if link.waitForExistence(timeout: 5) {
            for _ in 0..<6 where !link.isHittable { app.swipeUp() }
        }
        if link.exists { link.tap() }
        let create = app.buttons["lut.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        for _ in 0..<6 where !create.isHittable { app.swipeUp() }
        create.tap()
    }
}
