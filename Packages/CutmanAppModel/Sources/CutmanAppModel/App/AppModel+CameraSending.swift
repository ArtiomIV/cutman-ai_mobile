import CutmanTransfer
import Foundation

/// Decided when the operator starts recording, for every file of that take.
struct CameraTake: Codable, Sendable, Hashable {
    var since: Date
    var goesByItself: Bool
    /// It has a Standard for the regia, sent by itself or picked by hand;
    /// `nil` = written by an older version.
    var isForRegia: Bool?

    /// The files of older takes are in the queue, or left out, since long.
    static let kept = 50
}

/// The recordings of the app's camera follow «Invio automatico» like the
/// videos of the gallery (ARCHITETTURA § 5.3): what counts is the instant they
/// were started.
extension AppModel {
    /// A recording started now would be sent by itself.
    public var sendsCameraVideos: Bool { usesRegia && autoSend.session != nil }

    /// A recording started now has a Standard for the regia, whether it is sent
    /// by itself or not. A pairing that cannot be read is still one.
    public var recordsForRegia: Bool { usesRegia && (record != nil || isRecordUnreadable) || sendsCameraVideos }

    /// The regia is there, and what is recorded reaches it only when the
    /// operator picks it from the gallery.
    public var sendsByHand: Bool { usesRegia && record != nil && !sendsCameraVideos }

    /// The one running, or the last one, is sent by itself.
    public var isLastTakeSent: Bool { usesRegia && deps.preferences.cameraTakes.last?.goesByItself == true }

    /// The same for the one running, or the last one, as it was started.
    public var isLastTakeForRegia: Bool {
        deps.preferences.cameraTakes.last.map { $0.isForRegia ?? $0.goesByItself } ?? false
    }

    /// The operator starts recording. Written down before the first file
    /// exists: the switch, a crash or a relaunch change nothing for it.
    public func cameraStarts(at now: Date) {
        endAutoSendIfOver()
        let take = CameraTake(since: now, goesByItself: sendsCameraVideos, isForRegia: recordsForRegia)
        deps.preferences.cameraTakes = (deps.preferences.cameraTakes + [take]).suffix(CameraTake.kept)
    }

    /// Queues what the camera recorded with the switch on; the rest is left
    /// out, for good. Called when a recording is closed and at every wake: one
    /// left behind by a crash or by a failed save is found again.
    @discardableResult
    public func queueCameraRecordings() async -> Int {
        let ready = deps.camera.toSend()
        guard usesRegia else {
            await leaveOut(ready)
            return 0
        }
        let queued = await queue(ready)
        await leaveOut(ready.filter { !isRecordedWhileOn(startedAt: $0.creationDate) })
        return queued
    }

    /// Whether this one goes to the regia by itself.
    public func sendsRecording(startedAt date: Date) -> Bool { usesRegia && isRecordedWhileOn(startedAt: date) }

    /// One recorded by a version that wrote no take: the gallery's rule.
    func isRecordedWhileOn(startedAt date: Date?) -> Bool {
        guard let date else { return false }
        return deps.preferences.cameraTakes.last { $0.since <= date }?.goesByItself ?? isFilmedWhileOn(date)
    }

    // MARK: - Left out

    /// Never queued by itself later. Picking its gallery copy by hand queues it.
    private func leaveOut(_ recordings: [NewTransfer]) async {
        // Not known which are in the queue already: the next time.
        guard let rows = try? await deps.store.items() else { return }
        let present = Set(rows.map(\.recordingID))
        let dismissed = deps.preferences.dismissedRecordings
        let new = recordings.map(\.recordingID).filter { !present.contains($0) && !dismissed.contains($0) }
        if !new.isEmpty { deps.preferences.dismissedRecordings = dismissed.union(new) }
        await freeLeftOutRecordings()
    }

    public func isLeftOut(recordingID: String) -> Bool {
        deps.preferences.dismissedRecordings.contains(recordingID)
    }

    /// The movies nobody will send, once the gallery really has them: the
    /// phone does not keep two copies.
    public func freeLeftOutRecordings() async {
        let present = await recordingsInTheStore()
        let dismissed = deps.preferences.dismissedRecordings
        for new in deps.camera.toSend() where dismissed.contains(new.recordingID) && !present.contains(new.recordingID) {
            deps.camera.removed(recordingID: new.recordingID, deletingVideo: false)
        }
    }
}
