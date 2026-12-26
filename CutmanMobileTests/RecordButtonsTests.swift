import AVKit
import CutmanAppModel
import CutmanCamera
import Foundation
import Testing
import UIKit

@testable import CutmanMobile

/// The buttons of the phone (T16.44). No simulator has them: what iOS sends is
/// played here.
@MainActor
@Suite("Record with the buttons", .serialized)
struct RecordButtonsTests {
    private typealias Button = RecordButtons.Button
    private static let phones = [
        PhoneButtons(canListen: true, hasCameraControl: true), PhoneButtons(canListen: true, hasCameraControl: false),
    ]
    private static let phone = phones[0]
    private static let old = PhoneButtons(canListen: false, hasCameraControl: false)

    private static func moment(_ front: Bool, busy: Bool = false, recording: Bool = false, can: Bool = false) -> ButtonMoment {
        ButtonMoment(isInFront: front, isBusy: busy, isRecording: recording, canRecord: can)
    }

    private static let moments = [true, false].flatMap { front in
        [true, false].flatMap { busy in
            [true, false].flatMap { recording in
                [true, false].map { moment(front, busy: busy, recording: recording, can: $0) }
            }
        }
    }

    // MARK: - The rule

    @Test("a press counts only with the camera in front, not busy, and with something to do")
    func everyMoment() {
        let on = RecordButtons()
        for phone in Self.phones {
            for button in Button.allCases {
                for moment in Self.moments {
                    let act = on.act(button, at: moment, on: phone)
                    let expected: RecordButtons.Act? =
                        !moment.isInFront || moment.isBusy ? nil : moment.isRecording ? .stop : moment.canRecord ? .start : nil
                    #expect(act == expected, "\(moment)")
                    #expect(act == nil || on.listens(at: moment, on: phone), "what iOS keeps cannot count: \(moment)")
                }
            }
        }
    }

    @Test("when nothing can start the buttons go back to iOS; starting and closing they stay ours")
    func givenBack() {
        let on = RecordButtons()
        for phone in Self.phones {
            #expect(on.listens(at: Self.moment(true, can: true), on: phone))
            #expect(on.listens(at: Self.moment(true, busy: true), on: phone), "no volume on the screen while it starts")
            #expect(!on.listens(at: Self.moment(true), on: phone), "no space, too hot: nothing to do with them")
            #expect(!on.listens(at: Self.moment(false, can: true), on: phone), "a sheet: the volume is back")
        }
    }

    @Test("a sheet over a recording: nothing stops it, and Camera Control does not open the Camera of iOS")
    func sheetWhileRecording() {
        let on = RecordButtons()
        let moment = Self.moment(false, recording: true)
        #expect(on.act(.volumeUp, at: moment, on: Self.phones[0]) == nil && on.act(.others, at: moment, on: Self.phones[0]) == nil)
        #expect(on.listens(at: moment, on: Self.phones[0]))
        #expect(!on.listens(at: moment, on: Self.phones[1]), "without Camera Control there is only the volume to give back")
    }

    @Test("switched off, or before iOS 17.2: never ours")
    func off() {
        var off = RecordButtons()
        off.turn(false)
        for moment in Self.moments {
            #expect(!off.listens(at: moment, on: Self.phone) && off.act(.others, at: moment, on: Self.phone) == nil)
            #expect(!RecordButtons().listens(at: moment, on: Self.old))
            #expect(RecordButtons().act(.volumeUp, at: moment, on: Self.old) == nil)
        }
    }

    @Test("one button off does nothing, the other goes on; with none left all are off, and on again they are both back")
    func oneByOne() {
        var buttons = RecordButtons()
        let ready = Self.moment(true, can: true)
        buttons.use(.volumeUp, false)
        #expect(buttons.isOn && buttons.act(.volumeUp, at: ready, on: Self.phone) == nil)
        #expect(buttons.act(.others, at: ready, on: Self.phone) == .start)
        buttons.turn(false)
        #expect(!buttons.uses(.others))
        buttons.turn(true)
        #expect(!buttons.uses(.volumeUp) && buttons.uses(.others), "off and on keeps the choice")
        buttons.use(.others, false)
        #expect(!buttons.isOn && Button.allCases.allSatisfy { !buttons.uses($0) })
        buttons.turn(true)
        #expect(Button.allCases.allSatisfy(buttons.uses))
    }

    @Test("a press is one act: at the letting go, and only what it was for")
    func presses() {
        var presses = ButtonPresses()
        #expect(presses.hear(.others, .began, .start) == nil)
        #expect(presses.hear(.others, .ended, .start) == .start)
        // Down while it was starting, up when it records: not a stop.
        #expect(presses.hear(.others, .began, nil) == nil && presses.hear(.others, .ended, .stop) == nil)
        // Two together: the second finds the work of the first done.
        _ = presses.hear(.volumeUp, .began, .start)
        _ = presses.hear(.others, .began, .start)
        #expect(presses.hear(.volumeUp, .ended, .start) == .start && presses.hear(.others, .ended, .stop) == nil)
        // A sheet opened under the finger.
        _ = presses.hear(.others, .began, .stop)
        #expect(presses.hear(.others, .ended, nil) == nil)
        _ = presses.hear(.others, .began, .start)
        #expect(presses.hear(.others, .cancelled, .start) == nil)
        #expect(presses.hear(.others, .ended, .stop) == .stop, "one whose beginning did not come still counts")
    }

    // MARK: - The camera

    private struct Rig {
        let host: CameraHost
        let model: AppModel
        let memory: InMemoryKeyValueStore

        /// A whole press, as iOS tells it.
        @MainActor
        func press(_ button: RecordButtons.Button) async {
            host.hear(button, .began)
            await host.hear(button, .ended)?.value
        }

        @MainActor var isRecording: Bool { host.controller?.state == .recording }
    }

    private func opened(_ phone: PhoneButtons = phone) async throws -> Rig {
        let model = Fixture.cameraReady.makeModel()
        let memory = InMemoryKeyValueStore()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("buttons-\(UUID().uuidString)")
        let host = CameraHost(
            model: model,
            parts: CameraParts(
                makeDriver: { FixtureCamera(now: { Date() }) }, store: try RecordingStore(root: root), saveCopy: { _ in true },
                permissions: CameraPermissions(answer: { _ in .granted }, ask: { _ in }), memory: memory,
                freeSpace: { 200_000_000_000 }, battery: { nil }, phoneButtons: phone))
        #expect(!host.listensToButtons, "the camera is not open yet")
        host.scene(isActive: true, isBackground: false)
        await host.settled()
        #expect(host.controller?.state == .ready && host.listensToButtons)
        return Rig(host: host, model: model, memory: memory)
    }

    @Test("one press starts, the next stops, with either button")
    func startAndStop() async throws {
        let rig = try await opened()
        await rig.press(.others)
        #expect(rig.isRecording && rig.model.isCameraRecording)
        await rig.press(.volumeUp)
        #expect(!rig.isRecording)
        await rig.host.settled()
        #expect(rig.host.parts.store?.forRegia.count == 1)
    }

    @Test("pressed twice, or again while it starts: one recording, and it goes on")
    func twice() async throws {
        let rig = try await opened()
        rig.host.hear(.others, .began)
        let first = rig.host.hear(.others, .ended)
        rig.host.hear(.others, .began)
        await first?.value
        #expect(rig.isRecording)
        #expect(rig.host.hear(.others, .ended) == nil, "it went down before the recording was there")
        #expect(rig.isRecording)
        await rig.press(.others)
        #expect(!rig.isRecording)
    }

    @Test("with a sheet, a card, the file picker, the scanner or «modalità serata» nothing starts, and the buttons are of iOS")
    func covered() async throws {
        let rig = try await opened()
        func nothing(_ what: Comment) async {
            #expect(!rig.host.listensToButtons, what)
            await rig.press(.others)
            await rig.press(.volumeUp)
            #expect(!rig.isRecording, what)
        }
        for sheet in AppSheet.allCases {
            rig.model.sheet = sheet
            await nothing("\(sheet)")
        }
        rig.model.sheet = nil
        rig.host.card = .newPreset
        await nothing("card")
        rig.host.dismissCard()
        rig.host.isPickingLUT = true
        await nothing("picker")
        rig.host.isPickingLUT = false
        rig.host.scene(isActive: false, isBackground: false)
        await nothing("Control Centre")
        rig.host.scene(isActive: true, isBackground: false)
        rig.host.scanner(isShown: true)
        await nothing("scanner")
        rig.host.scanner(isShown: false)
        await rig.host.settled()
        rig.model.isEveningMode = true
        await nothing("evening")
        await CameraLooksTests.until("closed") { !rig.host.isOpen }
        rig.model.isEveningMode = false
        await CameraLooksTests.until("ours again") { rig.host.listensToButtons }
        rig.host.panel = .pro
        await rig.press(.others)
        #expect(rig.isRecording, "a panel leaves the red button in reach: the others too")
        await rig.press(.others)
    }

    @Test("settings opened while it records: a press does not stop it")
    func sheetOverARecording() async throws {
        let rig = try await opened()
        await rig.press(.others)
        rig.model.sheet = .settings
        for button in Button.allCases { await rig.press(button) }
        #expect(rig.isRecording && rig.host.listensToButtons)
        rig.model.sheet = nil
        await rig.press(.volumeUp)
        #expect(!rig.isRecording)
    }

    @Test("on the clean screen they record, and it stays clean")
    func clean() async throws {
        let rig = try await opened()
        rig.host.hideControls()
        await rig.press(.volumeUp)
        #expect(rig.isRecording && rig.host.isClean)
        await rig.press(.volumeUp)
        #expect(!rig.isRecording)
    }

    @Test("the choice is kept for the next launch; what cannot be read is as new")
    func kept() async throws {
        let rig = try await opened()
        #expect(RecordButtons(keptIn: InMemoryKeyValueStore()) == RecordButtons() && rig.host.buttons.isOn, "on by default")
        rig.host.buttons.use(.volumeUp, false)
        #expect(RecordButtons(keptIn: rig.memory) == rig.host.buttons && !rig.host.buttons.uses(.volumeUp))
        rig.host.buttons.turn(false)
        #expect(!rig.host.listensToButtons)
        await rig.press(.others)
        #expect(!rig.isRecording)
        rig.memory.set(Data("?".utf8), forKey: "camera.recordButtons")
        #expect(RecordButtons(keptIn: rig.memory) == RecordButtons())
    }

    // MARK: - The page and iOS

    @Test("the row of the home says the state in use")
    func words() {
        var buttons = RecordButtons()
        #expect(CameraWords.buttons(buttons, on: Self.old) == "Serve iOS 17.2")
        #expect(CameraWords.buttons(buttons, on: Self.phone) == "Registra")
        buttons.use(.volumeUp, false)
        #expect(CameraWords.buttons(buttons, on: Self.phone) == "Senza volume su")
        buttons.use(.volumeUp, true)
        buttons.use(.others, false)
        #expect(CameraWords.buttons(buttons, on: Self.phone) == "Solo volume su")
        buttons.turn(false)
        #expect(CameraWords.buttons(buttons, on: Self.phone) == "Spenti")
        #expect(SettingsPage.list.suffix(2) == [.buttons, .phone] && SettingsPage.buttons.parent == nil)
    }

    @Test("the interaction of iOS: off until asked, one, and silent")
    func interaction() {
        let view = ButtonsView()
        #expect(view.interactions.count == 1 && !view.isListening)
        view.listen(true)
        #expect(view.isListening)
        view.listen(false)
        #expect(!view.isListening)
        if #available(iOS 26, *) { #expect(AVCaptureEventInteraction.defaultCaptureSoundDisabled) }
    }

    @Test("the simulator has no Camera Control, and can listen")
    func thisPhone() {
        #expect(PhoneButtons.live == PhoneButtons(canListen: true, hasCameraControl: false))
    }
}
