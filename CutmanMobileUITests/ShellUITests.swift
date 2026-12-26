import XCTest

/// The camera with the three sheets over it.
@MainActor
final class ShellUITests: CutmanUITestCase {
    /// The camera first; every sheet opens, closes, and leaves it there. Both
    /// ways of the screen.
    func testTheThreeSheetsOverTheCamera() throws {
        continueAfterFailure = false
        for landscape in [false, true] {
            let app = launch("cameraReady", landscape: landscape, landscape ? ["-cutmanLandscape", "YES"] : [])
            waitForCamera(app)
            XCTAssertFalse(app.tabBars.firstMatch.exists)
            for sheet in ["transfers", "connections", "settings"] {
                open(sheet, app)
                keepScreenshot(of: app, named: "\(sheet)\(landscape ? "-land" : "")")
                app.buttons["Chiudi"].firstMatch.tap()
                waitFor("exists == false", element(app, "screen.\(sheet)"))
                XCTAssertTrue(app.buttons["camera.record"].isHittable)
            }
            // The picture beside the sheet closes it too.
            open("transfers", app)
            app.coordinate(withNormalizedOffset: CGVector(dx: landscape ? 0.2 : 0.5, dy: landscape ? 0.5 : 0.14)).tap()
            waitFor("exists == false", element(app, "screen.transfers"))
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
        waitFor("label CONTAINS 'Solo camera'", element(app, "connection.state"))
        keepScreenshot(of: app, named: "regia-spenta")

        knob.tap()
        let goingOn = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'in coda ripartono'")).firstMatch
        XCTAssertTrue(goingOn.waitForExistence(timeout: 20), "It does not say that the videos go on")
        XCTAssertEqual(toggle.value as? String, "1")
        // A video goes on at once: the drawing and the words say which.
        waitFor("label CONTAINS 'Invio alla regia' AND label CONTAINS 'Video 2 di 3'", element(app, "connection.state"), 20)
        keepScreenshot(of: app, named: "regia-riaccesa")
    }

    /// It tries by itself first; then the page says it, with the code of iOS.
    func testACameraThatDoesNotStart() throws {
        continueAfterFailure = false
        let app = launch("cameraReady", ["-cutmanCameraBroken", "11819"])
        let code = element(app, "camera.failure")
        XCTAssertTrue(code.waitForExistence(timeout: 60))
        XCTAssertEqual(code.label, "Codice: AVFoundation -11819")
        XCTAssertTrue(
            app.staticTexts["L'app continua a riprovare da sola. Se non basta, riavvia il telefono."].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'altra app'")).firstMatch.exists)
        keepScreenshot(of: app, named: "camera-non-accesa")
        app.buttons["Riprova"].tap()
        XCTAssertTrue(app.staticTexts["Accendo la fotocamera…"].waitForExistence(timeout: 3), "It does not say that it tries")
        keepScreenshot(of: app, named: "camera-riprova")
        XCTAssertTrue(code.waitForExistence(timeout: 20))
        // From here he sends why.
        open("settings", app)
        app.buttons["settings.phone"].tap()
        let report = app.buttons["settings.report"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        keepScreenshot(of: app, named: "registro-errori")
        report.tap()
        XCTAssertTrue(
            app.otherElements["ActivityListView"].waitForExistence(timeout: 20), "The share sheet of iOS is not there")
        keepScreenshot(of: app, named: "registro-condividi")

        let taken = launch("cameraReady", ["-cutmanCameraBroken", "11815"])
        XCTAssertTrue(
            taken.staticTexts["La sta usando un'altra app: chiudila. L'app riprova da sola."].waitForExistence(timeout: 60))
        keepScreenshot(of: taken, named: "camera-altra-app")
    }

    /// Alone, «Inquadra il QR», the scanner, «Annulla».
    func testNotPairedOpensTheScanner() throws {
        continueAfterFailure = false
        let app = launch("notPaired")

        guard element(app, "screen.connections").waitForExistence(timeout: 60) else {
            attachHierarchy(of: app)
            XCTFail("The app did not open on Connessioni")
            return
        }
        XCTAssertTrue(element(app, "connection.state").label.contains("Solo camera"))
        XCTAssertEqual(app.switches["connection.useRegia"].value as? String, "0")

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
            element(app, "screen.connections").waitForExistence(timeout: 10), "Annulla did not close the scanner")
    }

    /// While it records the scanner would take the camera: off, and it says so.
    func testNoScannerWhileRecording() throws {
        continueAfterFailure = false
        let app = launch("cameraRecording")
        waitFor("label == 'Ferma'", app.buttons["camera.record"], 60)
        open("connections", app)
        let scan = app.buttons["connection.scan"]
        XCTAssertFalse(scan.isEnabled)
        XCTAssertTrue(scan.label.contains("dopo la ripresa"), scan.label)
        keepScreenshot(of: app, named: "connessioni-registra")
        app.buttons["sheet.close"].tap()
        waitFor("label == 'Ferma'", app.buttons["camera.record"])
    }

    /// T16.18.E: record, stop, and the answer on the screen; the format
    /// locked meanwhile. The camera is the fixture's.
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
        XCTAssertFalse(app.buttons["camera.format"].isEnabled)
        XCTAssertEqual(record.frame.midY, place.midY, accuracy: 0.5, "the button moved")
        keepScreenshot(of: app, named: "camera-registra")
        record.tap()

        let notice = element(app, "camera.notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 20), "No answer after the stop")
        XCTAssertTrue(notice.label.contains("Video salvato"), notice.label)
        keepScreenshot(of: app, named: "camera-salvato")
        XCTAssertEqual(record.frame.midY, place.midY, accuracy: 0.5, "the button moved back")
    }

    /// «Togli» asks when the regia has a part of it, and then the row goes.
    func testAVideoIsTakenOffTheList() throws {
        continueAfterFailure = false
        let app = launch("removeConfirm")
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Togli '"))
        let yes = app.buttons["Togli"]
        XCTAssertTrue(yes.waitForExistence(timeout: 60), "no question")
        keepScreenshot(of: app, named: "invii-domanda")
        yes.tap()
        waitFor("exists == false", yes)
        let count = rows.count
        XCTAssertGreaterThan(count, 0)
        XCTAssertTrue(app.buttons["transfers.pick"].isHittable, "the way to the gallery stays in sight")
        rows.firstMatch.tap()
        if yes.waitForExistence(timeout: 2) { yes.tap() }
        waitFor("count == \(count - 1)", all: rows)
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
        app.buttons["sheet.close"].tap()
        let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: card)
        wait(for: [closed], timeout: 10)
        XCTAssertEqual(record.label, "Ferma")
    }

    /// «Invio automatico» turned off: a small sign on «Invii», and what is
    /// recorded stays in the gallery, said on the picture.
    func testRecordingWithTheSendingOff() throws {
        continueAfterFailure = false
        let app = launch("cameraReady")
        waitForCamera(app)
        let transfers = app.buttons["camera.transfers"]
        XCTAssertFalse((transfers.value as? String ?? "").contains("a mano"))
        open("connections", app)
        let toggle = app.switches["connection.autoSend"]
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        waitFor("value == '0'", toggle)
        keepScreenshot(of: app, named: "invio-spento")
        app.buttons["Chiudi"].firstMatch.tap()
        waitFor("exists == false", element(app, "screen.connections"))
        waitFor("value CONTAINS 'invio a mano'", transfers)
        keepScreenshot(of: app, named: "a-mano")

        let record = app.buttons["camera.record"]
        record.tap()
        waitFor("label == 'Ferma'", record, 20)
        record.tap()
        waitFor("label CONTAINS 'Salvato in galleria' AND label CONTAINS 'Non inviato'", element(app, "camera.notice"), 20)
        keepScreenshot(of: app, named: "non-inviato")
    }

    /// The scanner takes the camera; when it goes, the camera records again.
    func testTheCameraAfterTheScanner() throws {
        continueAfterFailure = false
        let app = launch("cameraReady")
        waitForCamera(app)
        open("connections", app)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Inquadra'")).firstMatch.tap()
        XCTAssertTrue(element(app, "screen.scanner").waitForExistence(timeout: 20))
        app.buttons["Annulla"].tap()
        waitFor("exists == false", element(app, "screen.scanner"))
        app.buttons["Chiudi"].firstMatch.tap()
        waitForCamera(app)
        let record = app.buttons["camera.record"]
        record.tap()
        waitFor("label == 'Ferma'", record, 20)
        keepScreenshot(of: app, named: "camera-dopo-scanner")
        record.tap()
        waitFor("label == 'Registra'", record, 20)
    }
}
