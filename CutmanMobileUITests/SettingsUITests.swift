import XCTest

/// The pages of «Impostazioni».
@MainActor
final class SettingsUITests: CutmanUITestCase {
    /// Without the Photos permission: said where it can be changed, and the
    /// movies that wait for a copy go only after a yes.
    func testMoviesWithoutACopyAreFreedAfterAYes() throws {
        continueAfterFailure = false
        let app = launch("cameraNoPhotos")
        XCTAssertTrue(element(app, "settings.page.file").waitForExistence(timeout: 60))
        let free = app.buttons["camera.free"]
        XCTAssertTrue(free.waitForExistence(timeout: 10))
        XCTAssertTrue(free.label.contains("3 video"), free.label)
        XCTAssertTrue(app.buttons["Apri Impostazioni"].exists)
        keepScreenshot(of: app, named: "copia-senza-permesso")
        XCTAssertTrue(app.buttons["place.gallery"].isSelected)
        app.buttons["place.none"].tap()
        let yes = app.buttons["Cancella dal telefono"]
        XCTAssertTrue(yes.waitForExistence(timeout: 10), "turning the copy off asks about the three")
        XCTAssertTrue(app.staticTexts["Cancellare 3 video dal telefono?"].exists)
        keepScreenshot(of: app, named: "copia-conferma")
        yes.tap()
        XCTAssertTrue(app.staticTexts["3 video cancellati dal telefono."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["place.none"].isSelected)
        waitFor("exists == false", free)
        app.buttons["sheet.back"].tap()
        waitFor("value == 'Solo regia'", app.buttons["settings.file"])
        keepScreenshot(of: app, named: "copia-liberati")
    }

    /// A tile opens its page, the page changes the camera, and back the tile
    /// says it.
    func testATileItsPageAndBack() throws {
        continueAfterFailure = false
        let app = launch("cameraReady")
        waitForCamera(app)
        open("settings", app)
        let tile = app.buttons["settings.format"]
        XCTAssertEqual(tile.value as? String, "4K 30 · Standard")
        keepScreenshot(of: app, named: "impostazioni")
        tile.tap()
        let hd = app.buttons["Risoluzione 1080p"]
        XCTAssertTrue(hd.waitForExistence(timeout: 10))
        let minutes = element(app, "settings.minutes")
        XCTAssertTrue(minutes.label.contains("4K 30 · HEVC · Rec.709"), minutes.label)
        hd.tap()
        waitFor("isSelected == true", hd)
        waitFor("label CONTAINS '1080p 30'", minutes)
        keepScreenshot(of: app, named: "impostazioni-formato")
        app.buttons["sheet.back"].tap()
        waitFor("value == '1080p 30 · Standard'", tile)
        for page in ["stabilization", "light", "lut", "preset", "file", "phone"] {
            app.buttons["settings.\(page)"].tap()
            XCTAssertTrue(element(app, "settings.page.\(page)").waitForExistence(timeout: 5), page)
            keepScreenshot(of: app, named: "impostazioni-\(page)")
            app.buttons["sheet.back"].tap()
        }
        app.buttons["sheet.close"].tap()
        XCTAssertTrue(app.buttons["camera.record"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["camera.format"].label.contains("1080p"), app.buttons["camera.format"].label)
    }

    /// S3: the choices of «Personalizzato», what they turn off, and the
    /// minutes that follow them.
    func testTheCustomFormat() throws {
        continueAfterFailure = false
        let app = launch("cameraSSD", ["-cutmanSSD", "absent", "-cutmanPage", "format"])
        let minutes = element(app, "settings.minutes")
        waitFor("label CONTAINS '4K 30 · HEVC · Rec.709'", minutes, 60)
        keepScreenshot(of: app, named: "formato")
        let custom = app.buttons["quality.custom"], log = app.buttons["Log"], hdr = app.buttons["HDR"]
        for _ in 0..<4 where !custom.isHittable { app.buttons["quality.standard"].swipeUp() }
        custom.tap()
        waitFor("isSelected == true", custom)
        for _ in 0..<4 where !hdr.isHittable { custom.swipeUp() }
        hdr.tap()
        waitFor("label CONTAINS 'HEVC · HDR'", minutes)
        keepScreenshot(of: app, named: "formato-personalizzato")
        app.buttons["H.264"].tap()
        waitFor("label CONTAINS 'H.264 · Rec.709'", minutes)
        XCTAssertFalse(hdr.isEnabled)
        XCTAssertFalse(log.isEnabled)
        XCTAssertTrue(app.buttons["Rec.709"].isSelected)
        let slider = element(app, "format.bitrate")
        for _ in 0..<4 where !slider.isHittable { hdr.swipeUp() }
        let before = minutes.label
        XCTAssertEqual(slider.value as? String, "60 Mb/s")
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.26, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)))
        waitFor("NOT value == '60 Mb/s'", slider)
        waitFor("NOT label == '\(before)'", minutes)
        keepScreenshot(of: app, named: "formato-h264")
        app.buttons["ProRes"].tap()
        waitFor("exists == false", slider)
        XCTAssertTrue(app.buttons["Tipo di ProRes: HQ"].exists)
        waitFor("label CONTAINS 'ProRes 422 · HDR'", minutes)
        keepScreenshot(of: app, named: "formato-prores")
        app.buttons["sheet.back"].tap()
        XCTAssertEqual(app.buttons["settings.format"].value as? String, "4K 30 · ProRes 422 HDR")
        app.buttons["settings.file"].tap()
        let files = element(app, "file.next")
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        XCTAssertTrue(files.label.contains("File 1 · Standard") && files.label.contains("File 2 · ProRes 422 · HDR"), files.label)
        keepScreenshot(of: app, named: "file-prores-sul-telefono")
    }

    /// The longest page: down to the slider it can be reached, with the bar
    /// always in sight.
    func testTheFormatPageLyingDownAndInEnglish() throws {
        continueAfterFailure = false
        for (landscape, language) in [(true, "it"), (false, "en"), (true, "en")] {
            let app = launch(
                "cameraSSD", landscape: landscape, language: language,
                ["-cutmanSSD", "absent", "-cutmanPage", "format", "-cutmanQuality", "custom"])
            let name = "formato-\(language)\(landscape ? "-land" : "")"
            let minutes = element(app, "settings.minutes"), slider = element(app, "format.bitrate")
            waitFor("label CONTAINS 'HEVC · HDR'", minutes, 60)
            keepScreen(named: name)
            for _ in 0..<8 where slider.frame.maxY > minutes.frame.minY { scrollThePage(app) }
            XCTAssertLessThanOrEqual(slider.frame.maxY, minutes.frame.minY, name)
            XCTAssertLessThanOrEqual(minutes.frame.maxY, element(app, "screen.settings").frame.maxY, name)
            keepScreen(named: name + "-2")
        }
        for (landscape, language) in [(true, "it"), (false, "en")] {
            let app = launch("cameraSSD", landscape: landscape, language: language, ["-cutmanPage", "file"])
            XCTAssertTrue(element(app, "file.next").waitForExistence(timeout: 60))
            keepScreen(named: "file-\(language)\(landscape ? "-land" : "")")
        }
    }

    /// Lying down XCTest takes what is on the right for out of sight: it does
    /// not swipe it, and `isHittable` is false. So the finger goes to a point
    /// of the app, and the tests look at the frames.
    private func scrollThePage(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.72)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.45)))
    }

    /// The whole screen: lying down XCTest cuts the picture of the app.
    private func keepScreen(named name: String) {
        let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screen.name = name
        screen.lifetime = .keepAlways
        add(screen)
    }

    /// Every sheet, and every page of the settings, has the same frame; the
    /// tiles are all in sight with room for one more row.
    func testTheSheetKeepsItsSize() throws {
        continueAfterFailure = false
        let app = launch("cameraReady")
        waitForCamera(app)
        open("settings", app)
        let sheet = element(app, "screen.settings")
        let frame = sheet.frame
        XCTAssertEqual(frame.height / app.frame.height, 0.75, accuracy: 0.03)
        let last = app.buttons["settings.phone"].frame
        XCTAssertLessThanOrEqual(last.maxY + 12 + 52, frame.maxY - 26 + 0.5, "one more row would scroll")
        for page in ["format", "stabilization", "light", "lut", "preset", "file", "phone"] {
            app.buttons["settings.\(page)"].tap()
            XCTAssertTrue(element(app, "settings.page.\(page)").waitForExistence(timeout: 5), page)
            XCTAssertEqual(sheet.frame, frame, page)
            app.buttons["sheet.back"].tap()
            XCTAssertTrue(element(app, "settings.home").waitForExistence(timeout: 5))
        }
        for other in ["connections", "transfers"] {
            app.buttons["sheet.close"].tap()
            waitFor("exists == false", app.buttons["sheet.close"])
            open(other, app)
            XCTAssertEqual(element(app, "screen.\(other)").frame, frame, other)
        }
    }

    /// Lying down the list stays: every page with one tap, no way back needed.
    func testTheListLyingDown() throws {
        continueAfterFailure = false
        let app = launch("cameraReady", landscape: true)
        waitForCamera(app)
        open("settings", app)
        XCTAssertTrue(element(app, "settings.page.format").exists)
        XCTAssertFalse(app.buttons["sheet.back"].exists)
        for page in ["stabilization", "light", "lut", "preset", "file", "phone", "format"] {
            let row = app.buttons["settings.\(page)"]
            XCTAssertTrue(row.isHittable, page)
            row.tap()
            XCTAssertTrue(element(app, "settings.page.\(page)").waitForExistence(timeout: 5), page)
            XCTAssertTrue(row.isSelected, page)
            keepScreenshot(of: app, named: "impostazioni-\(page)-land")
        }
        XCTAssertTrue(app.switches["settings.evening"].exists)
    }

    /// The most stabilized one is chosen from its drawing.
    func testStabilization() throws {
        continueAfterFailure = false
        let app = launch("cameraReady")
        waitForCamera(app)
        open("settings", app)
        XCTAssertEqual(app.buttons["settings.stabilization"].value as? String, "Standard")
        app.buttons["settings.stabilization"].tap()
        let off = app.buttons["stabilization.off"]
        XCTAssertTrue(off.waitForExistence(timeout: 5))
        off.tap()
        waitFor("isSelected == true", off)
        app.buttons["sheet.back"].tap()
        waitFor("value == 'Spenta'", app.buttons["settings.stabilization"])
    }

    /// While it records «Modalità serata» would close the camera, and the
    /// format is that of the file: off, and they say why.
    func testWhatWaitsForTheEndOfTheRecording() throws {
        continueAfterFailure = false
        let app = launch("cameraRecording")
        waitFor("label == 'Ferma'", app.buttons["camera.record"], 60)
        open("settings", app)
        let evening = app.switches["settings.evening"]
        XCTAssertFalse(evening.isEnabled)
        XCTAssertTrue(evening.label.contains("Dopo la ripresa"), evening.label)
        app.buttons["settings.format"].tap()
        XCTAssertTrue(app.staticTexts["Bloccato mentre registri."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Risoluzione 1080p"].isEnabled)
        app.buttons["sheet.close"].tap()
        waitFor("label == 'Ferma'", app.buttons["camera.record"])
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
    /// and «Non tenere una copia» is off and says why.
    func testWithoutTheRegiaTheGalleryIsNotAChoice() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let app = launch("cameraNoPhotos", landscape: landscape, ["-cutmanRegiaOff", "YES"])
            let gallery = app.buttons["place.gallery"], none = app.buttons["place.none"]
            XCTAssertTrue(gallery.waitForExistence(timeout: 60))
            XCTAssertTrue(gallery.isSelected)
            XCTAssertFalse(none.isEnabled)
            XCTAssertTrue((none.value as? String ?? "").contains("Senza la regia"))
            XCTAssertTrue(app.staticTexts["file.explained"].label.contains("La regia non è in uso"))
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = landscape ? "galleria-senza-regia-land" : "galleria-senza-regia"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            let settings = app.buttons["Apri Impostazioni"]
            let bottom = element(app, "screen.settings").frame.maxY
            for _ in 0..<6 where settings.frame.maxY > bottom { scrollThePage(app) }
            XCTAssertLessThanOrEqual(settings.frame.maxY, bottom, "the way to give the permission")
        }
    }

    /// O18b, from the page: «Annulla» brings the unsaved values back.
    func testUndoAChangeOfPresetInTheSettings() throws {
        continueAfterFailure = false
        let app = launch("settingsPresets")
        let first = app.buttons["preset.Interno"], second = app.buttons["preset.Ingressi"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        waitFor("label BEGINSWITH 'Interno, modificato'", first, 20)
        second.tap()
        waitFor("isSelected == true", second)
        keepScreenshot(of: app, named: "preset-annulla")
        app.buttons["camera.undo"].tap()
        waitFor("label BEGINSWITH 'Interno, modificato'", first)
        waitFor("exists == false", app.buttons["camera.undo"])
    }
}
