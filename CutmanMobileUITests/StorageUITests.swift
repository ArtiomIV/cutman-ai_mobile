import XCTest

/// «Salva» and «Dove salvare», with a false SSD (P1-P6).
@MainActor
final class StorageUITests: CutmanUITestCase {
    /// The two pages change the camera, and the top bar says it.
    func testSaveOnTheSSD() throws {
        continueAfterFailure = false
        let app = launch("cameraSSD")
        waitForCamera(app)
        let badge = element(app, "camera.saveFormat"), drive = element(app, "camera.drive")
        XCTAssertTrue(badge.waitForExistence(timeout: 20))
        XCTAssertEqual(badge.label, "Salva Log")
        XCTAssertTrue(drive.label.hasPrefix("SSD"), drive.label)
        open("settings", app)
        XCTAssertEqual(app.buttons["settings.file"].value as? String, "Log · Samsung T7")
        app.buttons["settings.file"].tap()
        let files = element(app, "file.next")
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        XCTAssertTrue(files.label.contains("Resta su Samsung T7") && files.label.contains("Va in regia"), files.label)
        // ProRes, then a place where it cannot go.
        app.buttons["file.saveFormat"].tap()
        let proRes = app.buttons["save.logProRes"]
        XCTAssertTrue(proRes.waitForExistence(timeout: 5))
        proRes.tap()
        waitFor("isSelected == true", proRes)
        app.buttons["sheet.back"].tap()
        app.buttons["file.savePlace"].tap()
        let gallery = app.buttons["place.gallery"]
        XCTAssertTrue(gallery.waitForExistence(timeout: 5))
        XCTAssertFalse(gallery.isEnabled)
        XCTAssertEqual(gallery.value as? String, "Il ProRes si salva solo su SSD.")
        // Back to what there was before the drives.
        app.buttons["sheet.back"].tap()
        app.buttons["file.saveFormat"].tap()
        app.buttons["save.standard"].tap()
        waitFor("isSelected == true", app.buttons["save.standard"])
        app.buttons["sheet.back"].tap()
        app.buttons["file.savePlace"].tap()
        waitFor("isEnabled == true", gallery)
        gallery.tap()
        waitFor("isSelected == true", gallery)
        app.buttons["sheet.close"].tap()
        waitFor("exists == false", badge)
        XCTAssertFalse(drive.exists)
    }

    /// «Invio automatico» off: the Standard for the regia is there all the same.
    func testWhatIsSentByHand() throws {
        continueAfterFailure = false
        for (state, hasLog) in [("byHand", true), ("missingByHand", false)] {
            let app = launch("cameraSSD", ["-cutmanSSD", state, "-cutmanPage", "file"])
            let files = element(app, "file.next")
            waitFor("label CONTAINS 'in regia lo mandi tu'", files, 60)
            waitFor(hasLog ? "label CONTAINS 'file Log'" : "NOT label CONTAINS 'file Log'", files)
            XCTAssertTrue(app.staticTexts["file.explained"].label.contains("L'invio automatico è spento"))
        }
    }

    /// Upright the camera is seen above «Crea LUT»: its notice once, under
    /// «Prima» and «Dopo».
    func testStillWritingUnderCreateLUT() throws {
        continueAfterFailure = false
        let app = launch("cameraSSD", ["-cutmanSSD", "writingCreate"])
        let notice = element(app, "camera.notice")
        waitFor("label CONTAINS 'sta ancora scrivendo'", notice, 60)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "camera.notice").count, 1)
        let labels = element(app, "camera.comparison")
        XCTAssertTrue(labels.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(labels.frame.maxY, notice.frame.minY)
        XCTAssertGreaterThanOrEqual(labels.frame.minY, element(app, "camera.drive").frame.maxY)
        keepScreenshot(of: app, named: "ssd-crea-lut")
    }

    /// iOS asks only after a tap here.
    func testThePermission() throws {
        continueAfterFailure = false
        let app = launch("cameraSSD", ["-cutmanSSD", "notAsked", "-cutmanPage", "savePlace"])
        let allow = app.buttons["place.allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 60))
        XCTAssertFalse(app.buttons["place.drive.T7"].exists)
        allow.tap()
        XCTAssertTrue(app.buttons["place.drive.T7"].waitForExistence(timeout: 10))
        XCTAssertFalse(allow.exists)
        let refused = launch("cameraSSD", ["-cutmanSSD", "refused", "-cutmanPage", "savePlace"])
        XCTAssertTrue(refused.buttons["Apri Impostazioni"].waitForExistence(timeout: 60), "after a no only iOS changes it")
    }

    /// The bar and a notice before the take, «Dove salvare» what to do.
    func testASSDThatCannotBeWritten() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let app = launch("cameraSSD", landscape: landscape, ["-cutmanSSD", "notWritable"])
            waitFor("label == 'SSD: non scrivibile'", element(app, "camera.drive"), 60)
            waitFor("label CONTAINS 'non può scrivere su questo SSD'", element(app, "camera.notice"))
            // In landscape XCTest cuts the picture.
            if !landscape { keepScreenshot(of: app, named: "ssd-non-scrivibile") }
        }
        let app = launch("cameraSSD", ["-cutmanSSD", "notWritable", "-cutmanPage", "savePlace"])
        let drive = app.buttons["place.drive.T7"]
        waitFor("value CONTAINS 'Formattarlo cancella tutto'", drive, 60)
        XCTAssertFalse(drive.isEnabled)
        keepScreenshot(of: app, named: "ssd-non-scrivibile-dove")
    }

    /// The take goes on without the SSD, and both the bar and a notice say it.
    func testPulledOutWhileRecording() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let app = launch("cameraSSD", landscape: landscape, ["-cutmanSSD", "unplugged"])
            waitFor("label == 'SSD: scollegato'", element(app, "camera.drive"), 60)
            XCTAssertTrue(element(app, "camera.notice").label.contains("La ripresa continua"))
            let record = app.buttons["camera.record"]
            XCTAssertEqual(record.label, "Ferma")
            keepScreenshot(of: app, named: landscape ? "ssd-scollegato-land" : "ssd-scollegato")
            record.tap()
            waitFor("label == 'Registra'", record, 20)
        }
    }
}
