import CutmanCamera
import UIKit

/// «Proporzioni» (T16.43): a 16:9 turns the commands by itself, also with the
/// phone upright, and a 9:16 keeps them upright.
extension CameraHost {
    var shape: VideoShape { controller?.book.current.shape ?? .auto }

    func choose(shape: VideoShape) async {
        await change { $0.shape = shape }
        guard isInUse, self.shape == shape, let isWide = shape.wantsLandscape, isWide != place.orientation.isLandscape
        else { return }
        // The camera turns: that has to be seen.
        panel = nil
        model.sheet = nil
    }

    /// What to turn the phone for; `nil` = it is held as the shape wants, or
    /// nobody knows.
    var shapeToTurnFor: VideoShape? {
        guard isInFront, !isStarting, !isRecording, card == nil, let held, let isWide = shape.wantsLandscape,
            isWide != ScreenOrientation.orientation(held).isLandscape
        else { return nil }
        return shape
    }

    /// «Torna ad Auto».
    func backToAutoShape() async { await change { $0.shape = .auto } }

    /// How the next file is turned, and the screen with it. Only the camera
    /// turns it: a sheet, the scanner and the evening mode are free.
    func followShape() {
        ScreenOrientation.keep(landscape: isInUse && model.sheet == nil ? shape.wantsLandscape : nil, held: held)
        controller?.setFileRotation(shape.rotation(held: held, screen: rotation))
        followHold()
    }

    /// The screen does not say how the phone is held when it is kept one way,
    /// here or by the lock of iOS: the camera does, from the gravity.
    private func followHold() {
        guard isInUse, shape != .auto, !isStarting, !isRecording else {
            holdFollower?.cancel()
            holdFollower = nil
            return
        }
        guard holdFollower == nil else { return }
        holdFollower = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let now = await driver?.captureRotation()
                guard !Task.isCancelled else { return }
                if now != held { held = now }
                followShape()
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }
}
