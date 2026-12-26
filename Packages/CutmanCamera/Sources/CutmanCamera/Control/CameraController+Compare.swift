import Foundation

/// The split picture: what its halves are, for the two labels. The line and
/// the labels are the screen's; the picture is already split, down the middle
/// of the video as it is seen.
public struct Comparison: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// «Confronta» in the LUT panel.
        case lut
        /// «Importa LUT», «Crea il tuo LUT».
        case candidate
        /// The PRO panel: on the left the light of before the change, worked
        /// out on the picture of now.
        case adjusting(ManualControl)
    }

    public var kind: Kind
    public var left: String
    public var right: String
}

/// Only on the screen: none of this ever reaches the file.
extension CameraController {
    /// What the halves of the picture are; `nil` = it is whole.
    public var comparison: Comparison? {
        guard !isSplitOffForRate, !isOnlyPicture else { return nil }
        if let adjusting {
            let name = adjusting.control == .iso ? "ISO " : ""
            let now = name + text(adjusting.control)
            return Comparison(
                kind: .adjusting(adjusting.control), left: String(localized: "Prima · \(name + adjusting.before)"),
                right: String(localized: "Adesso · \(now)"))
        }
        if candidate != nil { return Comparison(kind: .candidate, left: String(localized: "Prima"), right: String(localized: "Dopo")) }
        if isComparingLUT { return Comparison(kind: .lut, left: String(localized: "Senza LUT"), right: String(localized: "Con il LUT")) }
        return nil
    }

    /// Above 60 fps a recording needs the whole phone: the picture stays whole
    /// until the stop, then it splits again.
    public var isSplitOffForRate: Bool {
        guard let active, active.fps > Self.topAidsFPS else { return false }
        return state.isWriting
    }

    /// The reason to show next to «Confronta» when it cannot be used, or `nil`.
    public var compareOffText: String? {
        if isSplitOffForRate { return String(localized: "Mentre registri a \(String(active?.fps ?? 0)) fps il confronto è spento.") }
        return book.current.lutID == nil || isLUTMissing ? String(localized: "Scegli un LUT per confrontarlo.") : nil
    }

    /// With «Nessuno» there is nothing to compare.
    public var canCompareLUT: Bool {
        book.current.lutID != nil && !isLUTMissing && !isAway && !isSplitOffForRate
    }

    /// «Confronta». Also while recording: the file does not change.
    /// - Returns: whether it is on.
    @discardableResult
    public func compareLUT(_ on: Bool) -> Bool {
        isComparingLUT = on && canCompareLUT
        showPreview()
        return isComparingLUT
    }

    /// Shows a table that is not saved, on the right half; the file keeps the
    /// LUT in use. `nil` = away with it.
    public func preview(_ table: CubeLUT?) {
        stopCooking()
        show(candidate: table)
    }

    func show(candidate table: CubeLUT?) {
        candidate = isAway ? nil : table
        showPreview()
    }

    /// The finger touched ISO, shutter or white: from here on the left half
    /// keeps the light of now. Before the first change; more calls do nothing.
    /// - Returns: false for the focus and while recording: the picture stays
    ///   whole, the control works the same. No sum gives back what is out of
    ///   focus, and to focus the whole picture is needed.
    @discardableResult
    public func beginAdjusting(_ control: ManualControl) async -> Bool {
        if control == .focus {
            // A value of another control may still be on show.
            endAdjusting()
            return false
        }
        guard state == .ready else { return false }
        if adjustAsked != control { forgetAdjusting() }
        adjustAsked = control
        if adjusting?.control == control { return true }
        let mine = adjustRequest
        // «Auto» says little: the value iOS was using.
        let chosen = text(control)
        let before = await driver.readout()?.text(control) ?? chosen
        // Meanwhile the finger may have gone, or a recording begun.
        guard mine == adjustRequest, state == .ready else { return false }
        if adjusting?.control == control { return true }
        // Another control: another light of before.
        if adjusting != nil {
            adjusting = nil
            showPreview()
        }
        adjusting = (control, before)
        showPreview()
        return true
    }

    /// The finger left the control, or the panel closed.
    public func endAdjusting() {
        forgetAdjusting()
        guard adjusting != nil else { return }
        adjusting = nil
        showPreview()
    }

    /// An answer still on its way counts no more.
    private func forgetAdjusting() {
        adjustAsked = nil
        adjustRequest += 1
    }

    /// The picture as it is recorded, LUT included: no halves, no zebra, no
    /// contours. What was on is not forgotten, and comes back with `false`.
    /// The recording does not know.
    public func showOnlyPicture(_ on: Bool) {
        guard on != isOnlyPicture else { return }
        // The finger that was on the slider is not there any more.
        if on { endAdjusting() }
        isOnlyPicture = on
        showPreview()
    }

    /// The screen turned: clockwise degrees at which it shows the frame, as
    /// for `PreviewGeometry`.
    public func setPreviewRotation(_ degrees: Int) {
        previewRotation = degrees
        showPreview()
    }

    /// The picture is whole again.
    func endComparisons() {
        stopCooking()
        forgetAdjusting()
        adjusting = nil
        candidate = nil
        isComparingLUT = false
        showPreview()
    }

    /// Tells the camera, only what is new.
    func showPreview() {
        var setup = PreviewSetup()
        setup.rotation = previewRotation
        if isSplitOffForRate || isOnlyPicture {
            setup.split = .off
        } else if adjusting != nil {
            setup.split = .before
        } else if let candidate {
            setup.split = .candidate(candidate, intensity: 1)
        } else if isComparingLUT {
            setup.split = .lut
        }
        if !areAidsOffForRate, !isOnlyPicture {
            setup.peaking = aids.peaking
            setup.zebra = aids.zebra
        }
        guard setup != shownPreview else { return }
        shownPreview = setup
        driver.setPreview(setup)
    }

    private var isAway: Bool { state == .off || state.isUnavailable }
}
