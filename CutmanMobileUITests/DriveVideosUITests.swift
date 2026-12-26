import XCTest

/// «Video sul supporto», with the eight videos of the sketches (S15-S18).
@MainActor
final class DriveVideosUITests: CutmanUITestCase {
    private func video(_ app: XCUIApplication, _ number: Int) -> XCUIElement { app.buttons["drive.video.IMG_0\(number).MOV"] }

    func testWatchThenDeleteTwo() throws {
        continueAfterFailure = false
        let app = launch("cameraSSD", ["-cutmanDriveVideos", "list"])
        let first = video(app, 200)
        XCTAssertTrue(first.waitForExistence(timeout: 90))
        waitFor("label CONTAINS '3:12'", first, 30)
        XCTAssertTrue(first.label.contains("21:14") && first.label.contains("Log ProRes · 17 GB"), first.label)
        let summary = element(app, "drive.summary")
        XCTAssertTrue(summary.label.contains("Samsung T7") && summary.label.contains("8 video · 56 GB · 900 GB liberi"), summary.label)
        XCTAssertFalse(app.buttons["drive.video.vacanze.MOV"].exists)
        keepScreenshot(of: app, named: "video-supporto")

        first.tap()
        let play = app.buttons["watch.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        waitFor("label == 'Pausa'", play, 20)
        keepScreenshot(of: app, named: "video-supporto-guarda")
        play.tap()
        waitFor("label == 'Riproduci'", play)
        app.buttons["watch.close"].tap()
        waitFor("exists == false", play)

        app.buttons["drive.select"].tap()
        XCTAssertFalse(app.buttons["drive.delete"].isEnabled)
        first.tap()
        video(app, 199).tap()
        waitFor("isSelected == true", first)
        let delete = app.buttons["drive.delete"]
        waitFor("label CONTAINS 'Elimina 2 video · 31 GB'", delete)
        delete.tap()
        let title = app.staticTexts["Eliminare 2 video?"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["card.reason"].label.contains("non si recuperano"))
        // Nothing of them is on the phone.
        XCTAssertTrue(app.staticTexts["drive.onlyCopy"].label.contains("sono le uniche copie"))
        keepScreenshot(of: app, named: "video-supporto-domanda")
        app.buttons["card.cancel"].tap()
        waitFor("exists == false", title)
        XCTAssertTrue(first.isSelected && summary.label.contains("8 video"), "nothing was deleted")

        delete.tap()
        app.buttons["card.done"].tap()
        let said = element(app, "camera.notice")
        waitFor("label CONTAINS '2 video eliminati dal supporto'", said)
        XCTAssertTrue(said.label.contains("31 GB"), said.label)
        waitFor("exists == false", first)
        XCTAssertFalse(video(app, 199).exists)
        XCTAssertTrue(video(app, 198).exists && summary.label.contains("6 video"), summary.label)
        keepScreenshot(of: app, named: "video-supporto-eliminati")
        app.buttons["sheet.back"].tap()
        XCTAssertTrue(element(app, "settings.page.file").waitForExistence(timeout: 5))
        // S4: the row that opens it, with how many are left.
        let row = app.buttons["file.driveVideos"]
        waitFor("label CONTAINS 'Video sul supporto' AND label CONTAINS '6'", row)
        row.tap()
        waitFor("label CONTAINS '6 video'", summary, 10)
    }
}
