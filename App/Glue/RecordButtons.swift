import AVFoundation
import CutmanAppModel
import Foundation

/// «Registra con i pulsanti» (T16.44): which buttons of the phone start and
/// stop a recording. Of the app, not of a preset.
struct RecordButtons: Codable, Equatable {
    /// All that iOS lets an app tell apart: volume up, and every other button
    /// together (volume down, Camera Control).
    enum Button: CaseIterable {
        case volumeUp, others
    }

    private(set) var isOn = true
    private var volumeUp = true
    private var others = true

    func uses(_ button: Button) -> Bool {
        isOn && (button == .volumeUp ? volumeUp : others)
    }

    mutating func turn(_ on: Bool) { isOn = on }

    /// With none left all of them go back to iOS; switched on, both again.
    mutating func use(_ button: Button, _ on: Bool) {
        switch button {
        case .volumeUp: volumeUp = on
        case .others: others = on
        }
        guard !volumeUp, !others else { return }
        self = RecordButtons()
        isOn = false
    }

    // MARK: - Kept between launches

    private static let key = "camera.recordButtons"

    init() {}

    init(keptIn memory: any KeyValueStore) {
        self = memory.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    func keep(in memory: any KeyValueStore) {
        memory.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}

/// What this phone and its iOS can do with the buttons.
struct PhoneButtons: Equatable {
    /// iOS 17.2.
    var canListen: Bool
    var hasCameraControl: Bool

    static let live: PhoneButtons = {
        var phone = PhoneButtons(canListen: false, hasCameraControl: false)
        if #available(iOS 17.2, *) { phone.canListen = true }
        // Only asked: this session has no camera and never runs.
        if #available(iOS 18, *) { phone.hasCameraControl = AVCaptureSession().supportsControls }
        return phone
    }()
}

/// What the camera is doing when a button is pressed.
struct ButtonMoment: Equatable {
    /// On the screen, with nothing over it that asks for an answer.
    var isInFront: Bool
    /// Starting, or closing the file.
    var isBusy: Bool
    var isRecording: Bool
    var canRecord: Bool
}

extension RecordButtons {
    enum Act: Equatable {
        case start, stop
    }

    /// The buttons are the app's now, all of them or none: iOS has one switch.
    /// Otherwise they do what they do in iOS.
    func listens(at moment: ButtonMoment, on phone: PhoneButtons) -> Bool {
        guard isOn, phone.canListen else { return false }
        let isTaking = moment.isRecording || moment.isBusy
        if moment.isInFront { return isTaking || moment.canRecord }
        // Behind a sheet the volume comes back. Not where there is Camera
        // Control: given back, it opens the Camera of iOS, and leaving the app
        // ends the recording. There the buttons stay ours and do nothing.
        return isTaking && phone.hasCameraControl
    }

    /// What a press does; `nil` = nothing.
    func act(_ button: Button, at moment: ButtonMoment, on phone: PhoneButtons) -> Act? {
        guard uses(button), phone.canListen, moment.isInFront, !moment.isBusy else { return nil }
        if moment.isRecording { return .stop }
        return moment.canRecord ? .start : nil
    }
}

/// A press counts when the finger lets go, and only for what it would have done
/// when it went down: the second of two quick ones, or of two buttons together,
/// never undoes the first.
struct ButtonPresses {
    enum Phase {
        case began, ended, cancelled
    }

    private var begun: [RecordButtons.Button: RecordButtons.Act?] = [:]

    mutating func hear(_ button: RecordButtons.Button, _ phase: Phase, _ act: RecordButtons.Act?) -> RecordButtons.Act? {
        switch phase {
        case .began:
            begun.updateValue(act, forKey: button)
            return nil
        case .ended:
            guard let first = begun.removeValue(forKey: button) else { return act }
            return first == act ? act : nil
        case .cancelled:
            begun.removeValue(forKey: button)
            return nil
        }
    }
}
