import XCTest

/// LUT, PRO, presets, aids and the picture alone, from the bar over the picture.
@MainActor
final class ToolsUITests: CutmanUITestCase {
    /// The fixtures open a panel by themselves, a moment after the launch.
    func testChooseALUTRecordAndStop() throws {
        continueAfterFailure = false
        let app = launch("cameraReady")
        let pill = app.buttons["camera.pill.lut"]
        XCTAssertTrue(pill.waitForExistence(timeout: 60))
        waitFor("isEnabled == true", pill, 20)
        pill.tap()
        let cold = app.buttons["LUT Freddo"]
        XCTAssertTrue(cold.waitForExistence(timeout: 10))
        cold.tap()
        waitFor("value == 'Freddo'", pill)
        XCTAssertEqual(pill.label, "LUT")
        XCTAssertTrue(cold.isSelected)
        app.buttons["camera.lut.compare"].tap()
        let labels = element(app, "camera.comparison")
        XCTAssertTrue(labels.waitForExistence(timeout: 5))
        XCTAssertTrue(labels.label.contains("Senza LUT"), labels.label)
        let record = app.buttons["camera.record"]
        XCTAssertTrue(record.isHittable, "a panel covers «Registra»")
        record.tap()
        waitFor("label == 'Ferma'", record)
        // While recording the look still changes; nothing new is made.
        app.buttons["LUT Caldo"].tap()
        waitFor("value == 'Caldo'", pill)
        app.buttons["Nessun LUT"].firstMatch.tap()
        waitFor("value == 'Nessuno'", pill)
        app.buttons["LUT Caldo"].tap()
        keepScreenshot(of: app, named: "lut-registra")
        record.tap()
        let notice = element(app, "camera.notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 20))
        XCTAssertTrue(notice.label.contains("Video salvato"), notice.label)
        // A second tap on the pill closes.
        pill.tap()
        waitFor("exists == false", cold)
    }

    /// The ISO of the panel and that of the settings are one.
    func testTheISOIsTheSameEverywhere() throws {
        continueAfterFailure = false
        let app = launch("cameraReady")
        let pill = app.buttons["camera.pill.pro"]
        XCTAssertTrue(pill.waitForExistence(timeout: 60))
        waitFor("isEnabled == true", pill, 20)
        pill.tap()
        let iso = app.buttons["camera.pro.iso"]
        XCTAssertTrue(iso.waitForExistence(timeout: 10))
        XCTAssertEqual(iso.value as? String, "Auto")
        // The finger on the slider: fixed at once.
        let slider = element(app, "camera.slider.iso")
        let end = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).press(forDuration: 0.2, thenDragTo: end)
        waitFor("value != 'Auto'", iso)
        let fixed = try XCTUnwrap(iso.value as? String)
        XCTAssertGreaterThan(Int(fixed) ?? 0, 640, fixed)
        keepScreenshot(of: app, named: "pro-iso")
        // Whole again when the finger leaves.
        waitFor("exists == false", element(app, "camera.comparison"))
        open("settings", app)
        app.buttons["settings.camera"].tap()
        // The panel under the sheet has the same names.
        let page = element(app, "screen.cameraSettings")
        XCTAssertTrue(page.waitForExistence(timeout: 10))
        let same = page.descendants(matching: .any)["camera.slider.iso"].firstMatch
        XCTAssertTrue(same.waitForExistence(timeout: 10))
        XCTAssertEqual(same.value as? String, fixed)
        page.buttons["ISO automatico"].tap()
        waitFor("value BEGINSWITH 'Automatico'", same)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.14)).tap()
        XCTAssertTrue(iso.waitForExistence(timeout: 10), "the panel is where it was")
        waitFor("value == 'Auto'", iso)
    }

    /// The usual values with one tap, all the ways of the screen: everything
    /// inside it, «Registra» free.
    func testKelvinWithOneTap() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let app = launch("cameraPRO", landscape: landscape)
            let kelvin = app.buttons["camera.pro.whiteBalance"]
            XCTAssertTrue(kelvin.waitForExistence(timeout: 60))
            XCTAssertEqual(kelvin.label, "Kelvin")
            let screen = app.frame
            for value in ["3200", "4000", "4500", "5600", "6500"] {
                let button = app.buttons["\(value) kelvin"]
                XCTAssertTrue(button.isHittable, value)
                XCTAssertTrue(screen.contains(button.frame), value)
                XCTAssertGreaterThanOrEqual(button.frame.width, 43.5, value)
                XCTAssertFalse(button.isSelected, value)
            }
            app.buttons["3200 kelvin"].tap()
            waitFor("value == '3200 K'", kelvin)
            XCTAssertTrue(app.buttons["3200 kelvin"].isSelected)
            let record = app.buttons["camera.record"]
            XCTAssertTrue(record.isHittable)
            record.tap()
            waitFor("label == 'Ferma'", record)
            app.buttons["5600 kelvin"].tap()
            waitFor("value == '5600 K'", kelvin)
            app.buttons["camera.pro.tint"].tap()
            waitFor("label == 'Tinta'", element(app, "camera.slider.whiteBalance"))
            app.buttons["camera.pro.auto"].tap()
            waitFor("value == 'Auto'", kelvin)
            record.tap()
            waitFor("label == 'Registra'", record)
        }
    }

    /// Everything away but the picture and «REC», and back with a tap: the
    /// comparison too. The recording goes on.
    func testOnlyThePicture() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let app = launch("cameraReady", landscape: landscape)
            let clean = app.buttons["camera.clean"]
            XCTAssertTrue(clean.waitForExistence(timeout: 60))
            waitFor("isEnabled == true", clean, 20)
            if !landscape {
                app.buttons["camera.pill.lut"].tap()
                app.buttons["LUT Freddo"].tap()
                app.buttons["camera.lut.compare"].tap()
                XCTAssertTrue(element(app, "camera.comparison").waitForExistence(timeout: 5))
            }
            let record = app.buttons["camera.record"]
            record.tap()
            waitFor("label == 'Ferma'", record)
            clean.tap()
            let back = app.buttons["camera.showControls"]
            XCTAssertTrue(back.waitForExistence(timeout: 5))
            XCTAssertEqual(back.label, "Mostra i comandi")
            XCTAssertEqual(back.value as? String, "Sta registrando")
            waitFor("exists == false", record)
            for gone in ["camera.pill.lut", "camera.clean", "camera.settings", "camera.transfers", "camera.connections", "camera.format"] {
                XCTAssertFalse(app.buttons[gone].exists, gone)
            }
            XCTAssertFalse(element(app, "camera.comparison").exists)
            XCTAssertFalse(element(app, "camera.timer").exists)
            back.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.2)).tap()
            XCTAssertTrue(record.waitForExistence(timeout: 5))
            XCTAssertEqual(record.label, "Ferma", "still recording")
            if !landscape { XCTAssertTrue(element(app, "camera.comparison").exists) }
            record.tap()
            waitFor("label == 'Registra'", record)
        }
    }

    /// O7, O8, O18a: a new preset, a change, the way back.
    func testNewPresetChangeAndBack() throws {
        continueAfterFailure = false
        let app = launch("cameraReady")
        let pill = app.buttons["camera.pill.preset"]
        XCTAssertTrue(pill.waitForExistence(timeout: 60))
        waitFor("isEnabled == true", pill, 20)
        pill.tap()
        app.buttons["camera.preset.new"].tap()
        XCTAssertTrue(app.textFields["card.name"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["card.name"].value as? String, "Preset 1")
        app.buttons["card.done"].tap()
        waitFor("value == 'Preset 1'", pill)
        XCTAssertEqual(pill.label, "Preset")
        app.buttons["camera.pill.pro"].tap()
        app.buttons["camera.pro.auto"].tap()
        waitFor("value == 'Preset 1, modificato'", pill)
        pill.tap()
        XCTAssertEqual(app.staticTexts["camera.preset.state"].label, "Modificato: il preset resta com'era")
        keepScreenshot(of: app, named: "preset-modificato")
        open("settings", app)
        app.buttons["settings.camera"].tap()
        let link = app.buttons["settings.preset"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        XCTAssertEqual(link.value as? String, "Preset 1 *")
        link.tap()
        let back = app.buttons["preset.revert"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["preset.now"].label, "Preset 1, modificato")
        back.tap()
        waitFor("label == 'Preset 1'", app.staticTexts["preset.now"])
        waitFor("isEnabled == false", back)
        keepScreenshot(of: app, named: "preset-tornato")
    }

    /// The video goes without the LUT chosen: the pill says it, to VoiceOver too.
    func testAMissingLUTIsSaid() throws {
        continueAfterFailure = false
        let app = launch("cameraLUTMissing")
        let pill = app.buttons["camera.pill.lut"]
        XCTAssertTrue(pill.waitForExistence(timeout: 60))
        waitFor("value == 'palazzetto_vecchio, non si può leggere, si registra senza LUT'", pill, 20)
        waitFor("label CONTAINS 'non si può leggere'", element(app, "camera.notice"))
    }

    /// O20: each aid says whether it is on; too loud is written.
    func testAids() throws {
        continueAfterFailure = false
        let app = launch("cameraAidsLoud")
        let bars = element(app, "camera.audio")
        XCTAssertTrue(bars.waitForExistence(timeout: 60))
        waitFor("value == 'Troppo forte'", bars, 20)
        let audio = app.buttons["camera.aids.audio"]
        XCTAssertEqual(audio.value as? String, "Acceso")
        audio.tap()
        waitFor("exists == false", bars)
        XCTAssertEqual(audio.value as? String, "Spento")
        XCTAssertEqual(app.buttons["camera.aids.zebra"].value as? String, "Acceso")
        app.buttons["camera.pill.aids"].tap()
        waitFor("exists == false", audio)
    }
}
