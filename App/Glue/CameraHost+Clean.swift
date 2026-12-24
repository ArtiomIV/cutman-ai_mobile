import CutmanCamera
import Foundation

/// The clean screen: only the picture, to judge exposure and movement. The
/// recording does not know about it.
extension CameraHost {
    /// What brings the controls back by itself. A cut recording does too: it
    /// has its card.
    enum Trouble: CaseIterable {
        case noCamera, notStarted, noSpace, tooHot
    }

    private var troubles: Set<Trouble> {
        guard let controller else { return [.noCamera] }
        return Set(
            Trouble.allCases.filter {
                switch $0 {
                case .noCamera: controller.state == .off || controller.isUnavailable || controller.isSessionInterrupted
                case .notStarted: controller.startFailed
                case .noSpace: controller.space == .stop
                // As the app says it: recording is not possible any more. A
                // phone that is only hot goes on, and is left alone.
                case .tooHot: controller.isTooHotForRate
                }
            })
    }

    /// The button next to the eye.
    func hideControls() {
        guard let controller, isOpen, card == nil, cut == nil, model.sheet == nil, !troubles.contains(.noCamera) else { return }
        knownTroubles = troubles
        holding?.cancel()
        controller.showOnlyPicture(true)
        isClean = true
    }

    /// A tap anywhere, or something the operator must know.
    func showControls() {
        guard isClean else { return }
        isClean = false
        controller?.showOnlyPicture(false)
        // What came meanwhile.
        showLater()
        tellWaiting()
    }

    /// Only what is new: what was wrong already does not undo the choice.
    func followTroubles() {
        guard isClean else { return }
        let now = troubles
        if now.isSubset(of: knownTroubles) { knownTroubles = now } else { showControls() }
    }
}
