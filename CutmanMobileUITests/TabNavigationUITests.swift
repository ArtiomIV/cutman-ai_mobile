import XCTest

/// Launches the app on the «never paired» fixture (in memory: no Keychain,
/// no network), opens the five tabs, then walks the first screen a new
/// videomaker sees: «Connessione» and the scanner.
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
        ExpectedTab(label: "Camera", screenIdentifier: "screen.camera", screenshotName: "tab-camera"),
        ExpectedTab(label: "Video", screenIdentifier: "screen.videos", screenshotName: "tab-video"),
        ExpectedTab(
            label: "Trasferimenti", screenIdentifier: "screen.transfers", screenshotName: "tab-trasferimenti"),
        ExpectedTab(
            label: "Connessione", screenIdentifier: "screen.connection", screenshotName: "tab-connessione"),
        ExpectedTab(
            label: "Impostazioni", screenIdentifier: "screen.settings", screenshotName: "tab-impostazioni"),
    ]

    private func launch(_ fixture: String, landscape: Bool = false, _ more: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-cutmanFixture", fixture] + more
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    func testFiveTabsOpenTheirScreens() throws {
        try openEveryTab(of: launch("notPaired"))
    }

    /// T16.18.E: in landscape the camera hides the tab bar, and its arrow
    /// goes to «Video».
    func testFiveTabsInLandscape() throws {
        let app = launch("paired", landscape: true)
        XCTAssertTrue(element(app, "screen.connection").waitForExistence(timeout: 60))
        try openEveryTab(of: app, suffix: "-orizzontale")
    }

    private func openEveryTab(of app: XCUIApplication, suffix: String = "") throws {
        continueAfterFailure = false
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

            guard element(app, tab.screenIdentifier).waitForExistence(timeout: 10) else {
                attachHierarchy(of: app)
                XCTFail("Screen \(tab.screenIdentifier) not shown after tapping \(tab.label)")
                return
            }
            if tab.label == "Camera", !suffix.isEmpty {
                keepScreenshot(of: app, named: tab.screenshotName + suffix)
                let back = app.buttons["camera.back"]
                XCTAssertTrue(back.waitForExistence(timeout: 10) && back.isHittable, "No way out of the camera")
                back.tap()
                XCTAssertTrue(element(app, "screen.videos").waitForExistence(timeout: 10))
                continue
            }
            XCTAssertTrue(button.isSelected, "Tab \(tab.label) not selected after the tap")
            if tab.label != "Camera" {
                // The camera takes the whole screen: it has no title.
                XCTAssertTrue(app.navigationBars[tab.label].exists, "Title \(tab.label) missing")
            }
            keepScreenshot(of: app, named: tab.screenshotName + suffix)
        }
    }

    /// The switch itself, with videos in the queue: off says that they wait,
    /// and on that they go on. The pairing stays.
    func testTheRegiaOffAndOnAgain() throws {
        continueAfterFailure = false
        let app = launch("pairedQueue")
        let toggle = app.switches["connection.useRegia"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 60), "«Usa la regia» missing")
        XCTAssertEqual(toggle.value as? String, "1")
        keepScreenshot(of: app, named: "regia-accesa")

        // The words of the row are part of the switch: its knob is at the end.
        let knob = toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))
        knob.tap()
        let waiting = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'in coda aspettano'")).firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 10), "It does not say that the videos wait")
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertTrue(element(app, "Stato: Regia non in uso").waitForExistence(timeout: 10))
        keepScreenshot(of: app, named: "regia-spenta")

        knob.tap()
        let goingOn = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'in coda ripartono'")).firstMatch
        XCTAssertTrue(goingOn.waitForExistence(timeout: 20), "It does not say that the videos go on")
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertFalse(app.staticTexts["Collega questo telefono alla regia"].exists, "The pairing is gone")
        keepScreenshot(of: app, named: "regia-riaccesa")
    }

    /// N4, first and second phone: the explanation, «Inquadra il QR», the
    /// scanner, «Annulla».
    func testNotPairedConnectionOpensTheScanner() throws {
        continueAfterFailure = false
        let app = launch("notPaired")

        guard element(app, "screen.connection").waitForExistence(timeout: 60) else {
            attachHierarchy(of: app)
            XCTFail("The app did not open on Connessione")
            return
        }
        XCTAssertTrue(app.tabBars.buttons["Connessione"].isSelected, "Connessione is not the open tab")
        XCTAssertTrue(element(app, "Stato: Regia non in uso").exists, "Pill «Regia non in uso» missing")
        XCTAssertEqual(app.switches["connection.useRegia"].value as? String, "0")
        XCTAssertTrue(app.staticTexts["Collega questo telefono alla regia"].exists)

        let scan = app.buttons["Inquadra il QR"]
        XCTAssertTrue(scan.exists && scan.isHittable, "«Inquadra il QR» missing")
        keepScreenshot(of: app, named: "connessione-non-collegato")
        scan.tap()

        guard element(app, "screen.scanner").waitForExistence(timeout: 10) else {
            attachHierarchy(of: app)
            XCTFail("Scanner not shown")
            return
        }
        XCTAssertTrue(app.staticTexts["Inquadra il QR sullo schermo della regia"].exists)
        keepScreenshot(of: app, named: "scanner")
        // T16.18.E: it turns with the phone, and the way out stays.
        XCUIDevice.shared.orientation = .landscapeLeft
        let screen = app.windows.firstMatch
        let turned = expectation(
            for: NSPredicate { _, _ in screen.frame.width > screen.frame.height }, evaluatedWith: nil)
        wait(for: [turned], timeout: 10)
        XCTAssertTrue(app.buttons["Annulla"].isHittable, "«Annulla» missing in landscape")
        keepScreenshot(of: app, named: "scanner-orizzontale")

        app.buttons["Annulla"].tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element(app, "screen.scanner"))
        wait(for: [gone], timeout: 10)
        XCTAssertTrue(
            element(app, "screen.connection").waitForExistence(timeout: 10), "Annulla did not close the scanner")
    }

    /// T16.18.E: record, stop, and the answer on the screen; the settings
    /// closed meanwhile. The camera is the fixture's.
    func testCameraRecordsAndSaysSo() throws {
        continueAfterFailure = false
        let app = launch("cameraReady")
        let record = app.buttons["camera.record"]
        XCTAssertTrue(record.waitForExistence(timeout: 60))
        let ready = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: record)
        wait(for: [ready], timeout: 20)
        XCTAssertEqual(record.label, "Registra")
        let place = record.frame
        record.tap()

        let running = expectation(for: NSPredicate(format: "label == 'Ferma'"), evaluatedWith: record)
        wait(for: [running], timeout: 10)
        XCTAssertFalse(app.buttons["camera.settings"].isEnabled)
        XCTAssertFalse(app.buttons["camera.format"].isEnabled)
        let hidden = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.tabBars.firstMatch)
        wait(for: [hidden], timeout: 10)
        XCTAssertEqual(record.frame.midY, place.midY, accuracy: 0.5, "the button moved")
        keepScreenshot(of: app, named: "camera-registra")
        record.tap()

        let notice = element(app, "camera.notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 20), "No answer after the stop")
        XCTAssertTrue(notice.label.contains("Video salvato"), notice.label)
        keepScreenshot(of: app, named: "camera-salvato")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(record.frame.midY, place.midY, accuracy: 0.5, "the button moved back")
    }

    /// Hot phone: the transfers, opened over a running recording, say why
    /// nothing moves; closed, it is still recording.
    func testTransfersSayThePhoneIsHot() throws {
        continueAfterFailure = false
        let app = launch("cameraHeat")
        let record = app.buttons["camera.record"]
        XCTAssertTrue(record.waitForExistence(timeout: 60))
        let running = expectation(for: NSPredicate(format: "label == 'Ferma'"), evaluatedWith: record)
        wait(for: [running], timeout: 20)
        XCTAssertTrue(element(app, "camera.notice").waitForExistence(timeout: 20))
        app.buttons["camera.transfers"].tap()
        let card = app.staticTexts["Invio in pausa: il telefono è caldo. Riprende da solo quando si raffredda."]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        keepScreenshot(of: app, named: "trasferimenti-caldo")
        app.buttons["Chiudi"].tap()
        let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: card)
        wait(for: [closed], timeout: 10)
        XCTAssertEqual(record.label, "Ferma")
    }

    /// Without the Photos permission: said where it can be changed, and the
    /// movies that wait for a copy go only after a yes.
    func testMoviesWithoutACopyAreFreedAfterAYes() throws {
        continueAfterFailure = false
        let app = launch("cameraNoPhotos")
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
    func testCameraSettingsFromTheSettingsTab() throws {
        continueAfterFailure = false
        let app = launch("settings")
        let row = app.buttons["settings.camera"]
        XCTAssertTrue(row.waitForExistence(timeout: 60))
        row.tap()
        XCTAssertTrue(element(app, "screen.cameraSettings").waitForExistence(timeout: 10))
        let hd = app.buttons["Risoluzione 1080p"]
        XCTAssertTrue(hd.waitForExistence(timeout: 20))
        hd.tap()
        let chosen = expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: hd)
        wait(for: [chosen], timeout: 10)
        keepScreenshot(of: app, named: "impostazioni-camera")
    }

    // MARK: - LUT, PRO, presets (T16.19-T16.26)

    private func waitFor(_ format: String, _ element: XCUIElement, _ seconds: Double = 10) {
        wait(for: [expectation(for: NSPredicate(format: format), evaluatedWith: element)], timeout: seconds)
    }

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
            waitFor("value == 'Caldo 2'", app.buttons["camera.pill.lut"])
            XCTAssertTrue(element(app, "camera.notice").label.contains("in uso"))
        }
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
        app.buttons["camera.settings"].tap()
        XCTAssertTrue(element(app, "screen.cameraSettings").waitForExistence(timeout: 10))
        let same = element(app, "camera.slider.iso")
        XCTAssertTrue(same.waitForExistence(timeout: 10))
        XCTAssertEqual(same.value as? String, fixed)
        app.buttons["ISO automatico"].tap()
        waitFor("value BEGINSWITH 'Automatico'", same)
        app.buttons["Fatto"].tap()
        pill.tap()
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
            XCTAssertFalse(app.tabBars.firstMatch.isHittable)
            for gone in ["camera.pill.lut", "camera.clean", "camera.settings", "camera.back", "camera.format"] {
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
        app.buttons["camera.settings"].tap()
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

    /// Without the regia the gallery is the only place of the videos: on,
    /// not a choice, and it says why.
    func testWithoutTheRegiaTheGalleryIsNotAChoice() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let app = launch("cameraNoPhotos", landscape: landscape, ["-cutmanRegiaOff", "YES"])
            let gallery = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Copia in galleria'")).firstMatch
            XCTAssertTrue(gallery.waitForExistence(timeout: 60))
            let permission = app.buttons["Apri Impostazioni"]
            // By the words: a swipe that begins on a slider is the slider's.
            for _ in 0..<8 where !permission.isHittable {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.85))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.3)))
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
        waitFor("value == 'Il mio 2 sala'", app.buttons["camera.pill.lut"])
        keepScreenshot(of: app, named: "crea-in-uso")
    }

    /// The comparison shows the live picture, never a black box, from every
    /// way in: the tab «Impostazioni» (the camera is closed: it opens under the
    /// card, and the phone may have been turned meanwhile), the gear over the
    /// camera, and after a turn with the card open.
    func testTheComparisonIsNeverBlack() throws {
        continueAfterFailure = false
        let app = launch("cameraReady", ["-cutmanLayer", "YES", "-cutmanCameraDelay", "1.5"])
        XCTAssertTrue(app.buttons["camera.record"].waitForExistence(timeout: 60))
        waitFor("isEnabled == true", app.buttons["camera.record"], 20)

        app.tabBars.buttons["Impostazioni"].tap()
        openLUTsAndCreate(app)
        assertPicture(in: app, named: "crea-da-impostazioni")
        turn(app, .landscapeLeft)
        assertPicture(in: app, named: "crea-girato-land")
        turn(app, .portrait)
        assertPicture(in: app, named: "crea-raddrizzato")
        app.buttons["card.cancel"].tap()

        // Turned while the camera was closed.
        app.tabBars.buttons["Impostazioni"].tap()
        turn(app, .landscapeLeft)
        openLUTsAndCreate(app)
        assertPicture(in: app, named: "crea-da-impostazioni-land")
        app.buttons["card.cancel"].tap()
        turn(app, .portrait)

        let gear = app.buttons["camera.settings"]
        XCTAssertTrue(gear.waitForExistence(timeout: 10))
        waitFor("isEnabled == true", app.buttons["camera.record"], 20)
        gear.tap()
        openLUTsAndCreate(app, fromTab: false)
        assertPicture(in: app, named: "crea-da-ingranaggio")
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

    private func openLUTsAndCreate(_ app: XCUIApplication, fromTab: Bool = true) {
        let row = app.buttons["settings.camera"]
        // The tab keeps the page it was on.
        if fromTab, row.waitForExistence(timeout: 5) {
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

    private func turn(_ app: XCUIApplication, _ to: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = to
        let window = app.windows.firstMatch
        for _ in 0..<50 where (window.frame.width > window.frame.height) != to.isLandscape {
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// The pixels inside the slot, not what the hierarchy says of it: the ring
    /// of the false camera has light and dark ones.
    private func assertPicture(in app: XCUIApplication, named name: String) {
        let slot = element(app, "camera.slot")
        XCTAssertTrue(slot.waitForExistence(timeout: 20), name)
        var bright = 0.0
        for _ in 0..<20 {
            bright = brightShare(of: slot, in: app)
            if bright > 0.15 { break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screen.name = name
        screen.lifetime = .keepAlways
        add(screen)
        XCTAssertGreaterThan(bright, 0.15, "\(name): the slot is black")
    }

    /// How much of the middle of `element` is bright.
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
        return Double(pixels.filter { $0 > 120 }.count) / Double(pixels.count)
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

    private func keepScreenshot(of app: XCUIApplication, named name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func attachHierarchy(of app: XCUIApplication) {
        print(app.debugDescription)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "accessibility-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }
}
