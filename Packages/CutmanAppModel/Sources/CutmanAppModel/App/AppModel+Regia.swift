import CutmanTransfer
import Foundation

/// «Usa la regia» (ARCHITETTURA § 5.3). Off, the phone is a camera: nothing
/// is asked of the regia nor sent to it, and nothing is queued by itself. The
/// pairing and the queue stay, and go on when it is turned on again.
extension AppModel {
    /// Under the switch.
    public var regiaDetail: String {
        guard !usesRegia else { return "Se la spegni, il telefono fa solo da videocamera." }
        let waiting = Self.waitText(waitingCount)
        return ["I video che registri vanno solo in galleria.", waiting].compactMap { $0 }.joined(separator: " ")
    }

    /// The videos that go on by themselves when it is on.
    var waitingCount: Int { items.filter(Self.goesOnByItself).count }

    /// The videos in the queue while it is off.
    static func waitText(_ count: Int) -> String? {
        switch count {
        case 0: nil
        case 1: "1 video in coda aspetta: riparte quando la riaccendi."
        default: "\(count) video in coda aspettano: ripartono quando la riaccendi."
        }
    }

    static let regiaIsOff = "Accendi prima «Usa la regia», nella scheda Connessione."

    /// The switch. Off also turns «Invio automatico» off; on does not turn it
    /// on again.
    public func setUsesRegia(_ on: Bool) async {
        guard on != usesRegia else { return }
        // Closed while it was on: they are the regia's.
        let recorded = on ? [] : deps.camera.toSend()
        usesRegia = on
        if !on {
            connection = .off
            closeAutoSend()
        }
        let previous = regiaChange
        let change = Task {
            await previous?.value
            // Touched again meanwhile: the last one decides.
            guard self.usesRegia == on else { return }
            if on { await self.startUsingRegia() } else { await self.stopUsingRegia(recorded) }
        }
        regiaChange = change
        await change.value
    }

    private func startUsingRegia() async {
        toast.show("Regia in uso: la cerco…", .working)
        connection = record == nil && !isRecordUnreadable ? .notPaired : .checking
        // Turned off and on in one breath: it is still open.
        if let record, runtime == nil { await openRuntime(record) }
        await refresh()
        guard usesRegia else { return }
        let waiting = waitingCount
        if record == nil {
            toast.show("Regia in uso: inquadra il suo QR per collegarti.", .done)
        } else {
            toast.show(
                waiting == 0 ? "Regia in uso." : waiting == 1
                    ? "Regia in uso: il video in coda riparte." : "Regia in uso: i \(waiting) video in coda ripartono.",
                .done)
        }
        await retryUnpairings(force: true)
    }

    private func stopUsingRegia(_ recorded: [NewTransfer]) async {
        cutPasses()
        await endRuntime()
        // A preparation still writing must not meet the next queue.
        await passesEnded()
        if !usesRegia { connection = .off }
        await queue(recorded)
        // The last look of «Invio automatico»: what was filmed while it was on.
        await catchUpRecordings()
        await reloadItems()
        guard !usesRegia else { return }
        toast.show(["Regia non in uso.", Self.waitText(waitingCount)].compactMap { $0 }.joined(separator: " "), .done)
    }

    // MARK: - Recorded while it is off

    /// What the camera recorded while the regia was not in use: never queued
    /// by itself later. Picking its gallery copy by hand queues it.
    func leaveOutCameraRecordings() async {
        let present = await recordingsInTheStore()
        let dismissed = deps.preferences.dismissedRecordings
        let new = deps.camera.toSend().map(\.recordingID).filter { !present.contains($0) && !dismissed.contains($0) }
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
