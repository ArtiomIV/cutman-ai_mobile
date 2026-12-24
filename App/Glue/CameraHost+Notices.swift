import CutmanCamera

/// What the camera has to say now, one thing at a time.
extension CameraHost {
    /// Over the picture.
    var notice: CameraNotice? {
        // Under a sheet «Annulla» is on its page.
        current(message: message ?? (model.sheet == nil ? undoNotice : nil), hasAudio: hasMicrophone)
    }

    /// In a sheet that covers the camera, and over the picture alone: only what
    /// lasts. What an action did is in the message over everything.
    var lastingNotice: CameraNotice? {
        guard isOpen else { return nil }
        return current(message: nil, hasAudio: true)
    }

    private func current(message: CameraNotice?, hasAudio: Bool) -> CameraNotice? {
        CameraNotice.current(
            .init(
                startFailed: controller?.startFailed ?? false, notStarted: notStartedNotice, closing: closingNotice,
                beforeTake: beforeTakeNotice,
                isSessionInterrupted: controller?.isSessionInterrupted ?? false,
                isTooHotForRate: controller?.isTooHotForRate ?? false,
                fps: controller?.active?.fps ?? 0, isPausedForHeat: model.isSendingPausedForHeat,
                isRecording: isRecording, space: controller?.space ?? .enough,
                message: openingNotice ?? message,
                battery: batteryNotice, hasAudio: hasAudio))
    }
}
