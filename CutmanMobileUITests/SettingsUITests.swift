import XCTest

/// The pages of «Impostazioni».
@MainActor
final class SettingsUITests: CutmanUITestCase {
    private func openCameraPage(_ app: XCUIApplication) {
        let row = app.buttons["settings.camera"]
        XCTAssertTrue(row.waitForExistence(timeout: 60))
        row.tap()
    }

    /// Without the Photos permission: said where it can be changed, and the
    /// movies that wait for a copy go only after a yes.
    func testMoviesWithoutACopyAreFreedAfterAYes() throws {
        continueAfterFailure = false
        let app = launch("cameraNoPhotos")
        openCameraPage(app)
        XCTAssertTrue(element(app, "screen.cameraSettings").waitForExistence(timeout: 60))
        app.swipeUp()
        let free = app.buttons["camera.free"]
        XCTAssertTrue(free.waitForExistence(timeout: 10))
        XCTAssertTrue(free.label.contains("3 video"), free.label)
        XCTAssertTrue(app.buttons["Apri Impostazioni"].exists)
        keepScreenshot(of: app, named: "copia-senza-permesso")
        let copy = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Copia in galleria'")).firstMatch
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
    func testCameraSettingsPage() throws {
        continueAfterFailure = false
        let app = launch("settings")
        openCameraPage(app)
        XCTAssertTrue(element(app, "screen.cameraSettings").waitForExistence(timeout: 10))
        let hd = app.buttons["Risoluzione 1080p"]
        XCTAssertTrue(hd.waitForExistence(timeout: 20))
        hd.tap()
        let chosen = expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: hd)
        wait(for: [chosen], timeout: 10)
        keepScreenshot(of: app, named: "impostazioni-camera")
    }

    func testDeleteALUTAPresetUses() throws {
        continueAfterFailure = false
        let app = launch("settingsLUTDelete")
        let reason = app.staticTexts["card.reason"]
        XCTAssertTrue(reason.waitForExistence(timeout: 60))
        XCTAssertTrue(reason.label.contains("«Preset 5»"), reason.label)
        app.buttons["card.cancel"].tap()
        waitFor("exists == false", reason)
        app.buttons["more.Il mio 1"].tap()
        app.buttons["Elimina"].tap()
        XCTAssertTrue(reason.waitForExistence(timeout: 10))
        app.buttons["card.done"].tap()
        XCTAssertTrue(app.staticTexts["LUT «Il mio 1» eliminato. Era in uso: la camera passa a «Nessuno»."].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["more.Il mio 1"].exists)
        XCTAssertTrue(app.buttons["more.palazzetto_vecchio"].exists, "the damaged one can be deleted too")
        keepScreenshot(of: app, named: "lut-eliminato")
    }

    /// Without the regia the gallery is the only place of the videos: on,
    /// not a choice, and it says why.
    func testWithoutTheRegiaTheGalleryIsNotAChoice() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let app = launch("cameraNoPhotos", landscape: landscape, ["-cutmanRegiaOff", "YES"])
            openCameraPage(app)
            let gallery = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Copia in galleria'")).firstMatch
            XCTAssertTrue(gallery.waitForExistence(timeout: 60))
            let permission = app.buttons["Apri Impostazioni"]
            let side = landscape ? 0.32 : 0.12
            // By the words: a swipe that begins on a slider is the slider's.
            for _ in 0..<8 where !permission.isHittable {
                app.coordinate(withNormalizedOffset: CGVector(dx: side, dy: 0.85))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: side, dy: 0.3)))
            }
            XCTAssertTrue(permission.isHittable, "the way to give the permission")
            XCTAssertEqual(gallery.value as? String, "1")
            XCTAssertFalse(gallery.isEnabled)
            XCTAssertTrue(gallery.label.contains("la regia non è in uso"), gallery.label)
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = landscape ? "galleria-senza-regia-land" : "galleria-senza-regia"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
    }

    /// O18b, from the page: «Annulla» brings the unsaved values back.
    func testUndoAChangeOfPresetInTheSettings() throws {
        continueAfterFailure = false
        let app = launch("settingsPresets")
        let now = app.staticTexts["preset.now"]
        XCTAssertTrue(now.waitForExistence(timeout: 60))
        waitFor("label == 'Interno, modificato'", now, 20)
        app.buttons["preset.Ingressi"].tap()
        waitFor("label == 'Ingressi'", now)
        keepScreenshot(of: app, named: "preset-annulla")
        app.buttons["camera.undo"].tap()
        waitFor("label == 'Interno, modificato'", now)
        waitFor("exists == false", app.buttons["camera.undo"])
    }
}
