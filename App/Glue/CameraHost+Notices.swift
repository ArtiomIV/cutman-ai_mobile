import CutmanCamera
import UIKit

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
        guard isOpen else { return closingNotice }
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
                battery: batteryNotice, hasAudio: hasAudio, mayHear: mayHear,
                isInCall: parts.calls.isInCall, isSoundComing: controller?.isMicrophoneTaken ?? false))
    }

    // MARK: - Messages: for some seconds

    /// What nobody asked for: it does not take «Annulla» away.
    func tell(_ notice: CameraNotice) {
        if undoNotice != nil || unread != nil || !isInSight || !waitingNotices.isEmpty {
            tellNext(notice)
        } else {
            show(notice)
        }
    }

    /// The same, and what is on the screen stays until its time is over. It is
    /// shown for the whole of its own, again if something covers it.
    func tellNext(_ notice: CameraNotice) {
        // The same news again: only the last.
        waitingNotices.removeAll { $0.title == notice.title }
        waitingNotices.append(notice)
        tellWaiting()
    }

    /// Its turn: no offer and no answer is on the screen.
    func tellWaiting() {
        guard undoNotice == nil, message == nil, isInSight, !waitingNotices.isEmpty else { return }
        let next = waitingNotices.removeFirst()
        show(next)
        unread = next
    }

    /// The answer to an action: at once, whatever is there.
    func show(_ notice: CameraNotice) {
        clearMessage()
        message = notice
        UIAccessibility.post(notification: .announcement, argument: (closingNotice == nil ? notice : notice.withDoNotUnplug).spoken)
        hideMessage?.cancel()
        hideMessage = Task { [weak self, seconds = parts.messageSeconds] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            // Under a sheet nobody read it.
            if isInSight { unread = nil }
            clearMessage()
            tellWaiting()
        }
    }

    /// Something else takes its place.
    func clearMessage() {
        message = nil
        guard let unread else { return }
        self.unread = nil
        waitingNotices.insert(unread, at: 0)
    }
}
