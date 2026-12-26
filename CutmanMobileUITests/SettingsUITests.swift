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
        let place = app.buttons["file.savePlace"]
        XCTAssertEqual(place.value as? String, "Galleria")
        place.tap()
        app.buttons["place.none"].tap()
        let yes = app.buttons["Cancella dal telefono"]
        XCTAssertTrue(yes.waitForExistence(timeout: 10), "turning the copy off asks about the three")
        XCTAssertTrue(app.staticTexts["Cancellare 3 video dal telefono?"].exists)
        keepScreenshot(of: app, named: "copia-conferma")
        yes.tap()
        XCTAssertTrue(app.staticTexts["3 video cancellati dal telefono."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["place.none"].isSelected)
        app.buttons["sheet.back"].tap()
        waitFor("value == 'Solo regia'", place)
        XCTAssertFalse(free.exists)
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
        XCTAssertEqual(tile.value as? String, "4K · 30 fps")
        keepScreenshot(of: app, named: "impostazioni")
        tile.tap()
        let hd = app.buttons["Risoluzione 1080p"]
        XCTAssertTrue(hd.waitForExistence(timeout: 10))
        let minutes = element(app, "settings.minutes")
        XCTAssertTrue(minutes.label.contains("con 4K 30"), minutes.label)
        hd.tap()
        waitFor("isSelected == true", hd)
        waitFor("label CONTAINS 'con 1080p 30'", minutes)
        keepScreenshot(of: app, named: "impostazioni-formato")
        app.buttons["sheet.back"].tap()
        waitFor("value == '1080p · 30 fps'", tile)
        for page in ["stabilization", "light", "lut", "preset", "file", "buttons", "phone"] {
            app.buttons["settings.\(page)"].tap()
            XCTAssertTrue(element(app, "settings.page.\(page)").waitForExistence(timeout: 5), page)
            keepScreenshot(of: app, named: "impostazioni-\(page)")
            app.buttons["sheet.back"].tap()
        }
        app.buttons["sheet.close"].tap()
        XCTAssertTrue(app.buttons["camera.record"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["camera.format"].label.contains("1080p"), app.buttons["camera.format"].label)
    }

    /// Every sheet, and every page of the settings, has the same frame; the
    /// home is all in sight.
    func testTheSheetKeepsItsSize() throws {
        continueAfterFailure = false
        let app = launch("cameraReady")
        waitForCamera(app)
        open("settings", app)
        let sheet = element(app, "screen.settings")
        let frame = sheet.frame
        XCTAssertEqual(frame.height / app.frame.height, 0.75, accuracy: 0.03)
        let last = app.buttons["settings.phone"].frame
        XCTAssertLessThanOrEqual(last.maxY, frame.maxY - 26 + 0.5, "the home scrolls")
        for page in ["format", "stabilization", "light", "lut", "preset", "file", "buttons", "phone"] {
            app.buttons["settings.\(page)"].tap()
            XCTAssertTrue(element(app, "settings.page.\(page)").waitForExistence(timeout: 5), page)
            XCTAssertEqual(sheet.frame, frame, page)
            if page == "file" {
                app.buttons["file.savePlace"].tap()
                XCTAssertTrue(element(app, "settings.page.savePlace").waitForExistence(timeout: 5))
                XCTAssertEqual(sheet.frame, frame, "savePlace")
                app.buttons["sheet.back"].tap()
                XCTAssertTrue(element(app, "settings.page.file").waitForExistence(timeout: 5))
            }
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
        for page in ["stabilization", "light", "lut", "preset", "file", "buttons", "phone", "format"] {
            let row = app.buttons["settings.\(page)"]
            XCTAssertTrue(row.isHittable, page)
            row.tap()
            XCTAssertTrue(element(app, "settings.page.\(page)").waitForExistence(timeout: 5), page)
            XCTAssertTrue(row.isSelected, page)
            keepScreenshot(of: app, named: "impostazioni-\(page)-land")
        }
        XCTAssertTrue(app.switches["settings.evening"].exists)
    }

    /// «Pulsanti»: the main switch, one for each button iOS tells apart, and
    /// none left turns all of it off.
    func testTheButtons() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let app = launch("cameraReady", landscape: landscape)
            waitForCamera(app)
            open("settings", app)
            let way = app.buttons["settings.buttons"]
            XCTAssertEqual(way.value as? String, "Registra")
            way.tap()
            let all = app.switches["buttons.on"], up = app.switches["buttons.volumeUp"], others = app.switches["buttons.others"]
            XCTAssertTrue(all.waitForExistence(timeout: 5))
            XCTAssertTrue(others.label.contains("Volume giù e Controllo fotocamera"), others.label)
            XCTAssertEqual([all, up, others].map { $0.value as? String }, ["1", "1", "1"])
            keepScreen(landscape ? "pulsanti-land" : "pulsanti")
            flip(up, in: app)
            waitFor("value == '0'", up)
            XCTAssertEqual(all.value as? String, "1")
            keepScreen(landscape ? "pulsanti-senza-su-land" : "pulsanti-senza-su")
            flip(others, in: app)
            waitFor("value == '0'", all)
            waitFor("isEnabled == false", up)
            keepScreen(landscape ? "pulsanti-spenti-land" : "pulsanti-spenti")
            if !landscape {
                app.buttons["sheet.back"].tap()
                waitFor("value == 'Spenti'", way)
                way.tap()
            }
            flip(all, in: app)
            waitFor("value == '1'", up)
            XCTAssertEqual(others.value as? String, "1")
        }
    }

    /// The page on the phones that have less, and in English.
    func testTheButtonsOfOtherPhones() throws {
        continueAfterFailure = false
        for (phone, language) in [("volume", "it"), ("none", "it"), (nil, "en")] {
            let app = launch("cameraSettings", language: language, ["-cutmanPage", "buttons"] + (phone.map { ["-cutmanButtons", $0] } ?? []))
            XCTAssertTrue(app.switches["buttons.on"].waitForExistence(timeout: 60))
            XCTAssertEqual(app.switches["buttons.on"].isEnabled, phone != "none")
            XCTAssertEqual(app.switches["buttons.others"].exists, phone != "none")
            if phone == "volume" {
                XCTAssertFalse(app.switches["buttons.others"].label.contains("Controllo fotocamera"))
            }
            keepScreenshot(of: app, named: "pulsanti-\(phone ?? language)")
        }
    }

    /// The whole screen: that of the app is cut when it lies down.
    private func keepScreen(_ name: String) {
        let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screen.name = name
        screen.lifetime = .keepAlways
        add(screen)
    }

    /// The knob: a tap in the middle of a wide switch does not turn it.
    private func flip(_ card: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<3 where !card.isHittable {
            if card.frame.midY > app.frame.midY { app.swipeUp() } else { app.swipeDown() }
        }
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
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
            let place = app.buttons["file.savePlace"]
            XCTAssertTrue(place.waitForExistence(timeout: 60))
            XCTAssertTrue(app.buttons["Apri Impostazioni"].isHittable, "the way to give the permission")
            XCTAssertEqual(place.value as? String, "Galleria")
            XCTAssertTrue(app.staticTexts["file.explained"].label.contains("La regia non è in uso"))
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = landscape ? "galleria-senza-regia-land" : "galleria-senza-regia"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            place.tap()
            let none = app.buttons["place.none"]
            XCTAssertTrue(none.waitForExistence(timeout: 10))
            XCTAssertFalse(none.isEnabled)
            XCTAssertTrue((none.value as? String ?? "").contains("Senza la regia"))
            XCTAssertTrue(app.buttons["place.gallery"].isSelected)
        }
    }

    /// T16.46: all the values back from any page, and «Annulla» brings the
    /// ones of before back, upright and lying down.
    func testRestoreTheValuesAndUndo() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let name = landscape ? "ripristina-land" : "ripristina"
            let app = launch("settingsPresets", landscape: landscape)
            let preset = app.buttons["preset.Interno"], arrow = app.buttons["sheet.restore"]
            // Lying down it lies over the header for its seconds: a tap there is its own.
            let toast = app.staticTexts["toast"]
            XCTAssertTrue(preset.waitForExistence(timeout: 60))
            waitFor("label BEGINSWITH 'Interno, modificato'", preset, 20)
            XCTAssertEqual(arrow.label, "Ripristina")
            arrow.tap()
            let ofApp = app.buttons["restore.app"], ofPreset = app.buttons["restore.preset"], cancel = app.buttons["card.cancel"]
            XCTAssertTrue(ofApp.waitForExistence(timeout: 5))
            XCTAssertEqual(ofPreset.label, "Valori del preset «Interno». 4K 30 · Contrasto · Standard · ISO 640 · 1/100 · 50 Hz")
            XCTAssertEqual(ofApp.label, "Valori di partenza dell'app. 4K 30 · Nessun LUT · Standard · ISO auto · 50 Hz")
            XCTAssertTrue(cancel.isHittable)
            Thread.sleep(forTimeInterval: 0.4)
            keepScreen(named: name)
            cancel.tap()
            waitFor("exists == false", ofApp)
            XCTAssertTrue(preset.label.hasPrefix("Interno, modificato"), "nothing changed")

            arrow.tap()
            ofApp.tap()
            let undo = app.buttons["camera.undo"]
            XCTAssertTrue(undo.waitForExistence(timeout: 10))
            waitFor("isSelected == false", preset)
            XCTAssertTrue(preset.label.hasPrefix("Interno. "), "saved as it was")
            keepScreen(named: "\(name)-fatto")
            arrow.tap()
            waitFor("isEnabled == false", ofApp)
            XCTAssertEqual(ofApp.value as? String, "Sono già i valori in uso.")
            XCTAssertFalse(ofPreset.exists, "none is in use")
            keepScreen(named: "\(name)-spento")
            cancel.tap()
            undo.tap()
            XCTAssertTrue(toast.waitForExistence(timeout: 5))
            keepScreen(named: "\(name)-annullato")
            waitFor("exists == false", toast)
            waitFor("label BEGINSWITH 'Interno, modificato'", preset)
            XCTAssertTrue(preset.isSelected)

            arrow.tap()
            ofPreset.tap()
            waitFor("label BEGINSWITH 'Interno. '", preset)
            undo.tap()
            waitFor("label BEGINSWITH 'Interno, modificato'", preset)
            waitFor("exists == false", toast)

            // The value itself, and the pages without the arrow.
            app.buttons[landscape ? "settings.light" : "sheet.back"].tap()
            if !landscape {
                let light = app.buttons["settings.light"]
                XCTAssertTrue(light.waitForExistence(timeout: 5))
                XCTAssertFalse(arrow.exists, "not on the tiles")
                XCTAssertEqual(light.value as? String, "ISO 1600 · 50 Hz")
                light.tap()
            }
            XCTAssertTrue(element(app, "settings.page.light").waitForExistence(timeout: 5))
            arrow.tap()
            ofApp.tap()
            XCTAssertTrue(undo.waitForExistence(timeout: 10))
            keepScreen(named: "\(name)-luce")
            if !landscape {
                app.buttons["sheet.back"].tap()
                waitFor("value == 'ISO auto · 50 Hz'", app.buttons["settings.light"])
            }
            app.buttons["settings.phone"].tap()
            XCTAssertTrue(element(app, "settings.page.phone").waitForExistence(timeout: 5))
            waitFor("exists == false", arrow)
        }
    }

    /// In English with the largest type, on the page with the longest title:
    /// it scrolls to «Cancel».
    func testRestoreWithTheLargestType() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let app = launch(
                "cameraSettings", landscape: landscape, language: "en",
                [
                    "-cutmanPage", "stabilization", "-UIPreferredContentSizeCategoryName",
                    "UICTContentSizeCategoryAccessibilityXXXL",
                ])
            let arrow = app.buttons["sheet.restore"], cancel = app.buttons["card.cancel"]
            XCTAssertTrue(arrow.waitForExistence(timeout: 60))
            XCTAssertEqual(arrow.label, "Reset")
            keepScreen(named: landscape ? "ripristina-en-pagina-land" : "ripristina-en-pagina")
            arrow.tap()
            XCTAssertTrue(app.buttons["restore.preset"].waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 0.4)
            keepScreen(named: landscape ? "ripristina-en-land" : "ripristina-en")
            for _ in 0..<3 where !cancel.isHittable { element(app, "restore.card").swipeUp() }
            cancel.tap()
            waitFor("exists == false", cancel)
        }
    }

    /// Whole also lying down, where that of the app is cut.
    private func keepScreen(named name: String) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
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
