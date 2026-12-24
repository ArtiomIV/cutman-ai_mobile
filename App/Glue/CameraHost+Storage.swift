import CutmanAppModel
import CutmanCamera
import Foundation

/// «Salva» and «Dove salvare» inside the app: what a drive did, on the screen,
/// and the files cut on it.
extension CameraHost {
    /// What was said already.
    struct StorageSeen {
        var take: StorageNotice?
        var earlier: StorageNotice?
        var isClosing = false
    }

    // MARK: - Files cut on a drive

    func followDrives(of controller: CameraController) {
        controller.storage.driveAppeared = { [weak self] in
            Task { await self?.recoverFromDrives() }
        }
    }

    private func recoverFromDrives() async {
        guard let found = await parts.store?.recoverFromDrives().compactMap(\.kind.drive), let last = found.last else {
            return
        }
        tellNext(
            CameraNotice(
                tone: .good, title: "Video recuperato sull'SSD",
                detail: "Si era interrotto: \(last.fileName), su \(last.driveName)."))
    }

    // MARK: - Lasting notices

    /// The only file waits for the drive: before anything else.
    var openingNotice: CameraNotice? {
        controller?.storage.takeNotice == .openingDrive ? CameraWords.storage(.openingDrive) : nil
    }

    /// Why the recording did not start, when it was the drive. It stays until
    /// the next one: what has to be said of the drive is said here.
    var notStartedNotice: CameraNotice? {
        let isDrive = controller?.storage.takeNotice == .driveDidNotOpen
        guard isDrive || isDriveNewsKept else { return nil }
        var notice = isDrive ? CameraWords.storage(.driveDidNotOpen) : .notStarted
        if isDriveNewsKept, closingNotice == nil { notice.detail? += " L'SSD lo puoi staccare." }
        return notice
    }

    var closingNotice: CameraNotice? { controller?.storage.closingNotice.map(CameraWords.storage) }

    /// Where the next take would go, when it is not where the operator chose.
    var beforeTakeNotice: CameraNotice? {
        guard let controller, controller.state == .ready, let active = controller.active,
            case let plan = controller.nextPlan,
            let notice = controller.storage.notice(for: plan, active.resolution, fps: active.fps),
            // For a Standard the settings say it, as before there were drives.
            notice != .keptInGallery || plan.second != nil
        else { return nil }
        return CameraWords.storage(notice)
    }

    // MARK: - Said once

    /// After what is on the screen: also «Video salvato» is read.
    func followStorage() {
        guard let storage = controller?.storage else { return }
        let before = seenStorage
        seenStorage = StorageSeen(
            take: storage.takeNotice, earlier: storage.earlierNotice, isClosing: storage.closingNotice != nil)
        if let notice = storage.earlierNotice, notice != before.earlier {
            showControls()
            tellNext(CameraWords.earlier(notice))
        }
        if let notice = storage.takeNotice, notice != before.take {
            switch notice {
            case .openingDrive, .driveDidNotOpen: break
            // The card of a recording that was cut says it.
            case .secondStopped where cut != nil && isLastTakeOnlyOnDrive: break
            default:
                showControls()
                tellNext(CameraWords.storage(notice))
            }
        }
        if before.isClosing, !seenStorage.isClosing { isDriveNewsKept = true }
        guard isDriveNewsKept, !isUsingDrive, controller?.startFailed == false else { return }
        isDriveNewsKept = false
        // It is out already.
        if case .secondStopped(.disconnected, _, _, _) = storage.takeNotice { return }
        tellNext(CameraWords.driveIsFree)
    }

    /// A take writes there, is about to, or is being closed.
    private var isUsingDrive: Bool {
        let isBusy = isStarting || controller?.state == .opening || isRecording
        return closingNotice != nil || isBusy && lastSecond?.isOnDrive == true
    }

    /// A take begins: «lo puoi staccare» may not be true any more, and waits.
    func keepDriveNews() {
        if waitingNotices.contains(CameraWords.driveIsFree) {
            waitingNotices.removeAll { $0 == CameraWords.driveIsFree }
            isDriveNewsKept = true
        } else if controller?.startFailed == true {
            // Said with the reason it had not started.
            isDriveNewsKept = false
        }
    }

    // MARK: - The last take

    private var lastSecond: TakePlan.Second? { controller?.storage.takePlan?.second }

    private var isLastTakeOnlyOnDrive: Bool {
        guard let plan = controller?.storage.takePlan else { return false }
        return plan.main == nil && plan.second?.isOnDrive == true
    }

    /// Whether some file of the last take is in the gallery too, or will be.
    var isLastTakeCopied: Bool {
        guard hasPhotos, let plan = controller?.storage.takePlan else { return false }
        return plan.main?.galleryCopy == true || plan.second?.place == .phone
            || plan.main != nil && !model.isLastTakeSent
    }

    /// The operator pressed stop.
    func savedNotice(_ closed: ClosedRecording) -> CameraNotice {
        var notice = CameraWords.saved(
            closed, connection: connectionForLastTake, isHot: isTooHotToSend, copy: isLastTakeCopied)
        guard closed.files > 0, lastSecond?.isOnDrive == true, let storage = controller?.storage else { return notice }
        if isLastTakeOnlyOnDrive {
            notice = CameraNotice(
                tone: .good, title: "Video salvato", detail: "\(CameraWords.length(closed.seconds)) · sull'SSD")
        }
        if storage.closingNotice != nil {
            notice.tone = .warning
            notice.detail = "L'SSD sta ancora scrivendo: non staccarlo."
        }
        return notice
    }

    /// On the card of a recording something else ended.
    func cutText(_ closed: ClosedRecording) -> String {
        guard closed.files > 0, isLastTakeOnlyOnDrive, let storage = controller?.storage else {
            return CameraWords.cutText(
                closed, connection: connectionForLastTake, isHot: isTooHotToSend, copy: hasPhotos)
        }
        if let closing = storage.closingNotice { return CameraWords.storage(closing).spoken }
        if case .secondStopped? = storage.takeNotice, let stop = storage.takeNotice {
            return CameraWords.storage(stop).spoken
        }
        return "Il video di \(CameraWords.length(closed.seconds)) è salvo sull'SSD."
    }

    /// The copies of a recording were tried.
    func copyNotice(leftOut: Bool, failed: [UUID]) -> CameraNotice? {
        let missing = failed.compactMap { parts.store?.recording($0)?.kind }
        let standards = Set((parts.store?.forRegia ?? []).compactMap(\.kind.take))
        // The other file of the same recording is where it must be.
        if !missing.isEmpty, missing.allSatisfy({ !$0.isForRegia && $0.take.map(standards.contains) == true }) {
            return CameraWords.logNotCopied(hasPhotos: hasPhotos)
        }
        return copyNotice(leftOut: leftOut, failed: !failed.isEmpty)
    }
}

extension AppModel {
    /// Of the take that runs, as decided when it started (`cameraStarts`);
    /// without one, of the next.
    var regiaUse: RegiaUse {
        guard isCameraRecording ? isLastTakeForRegia : recordsForRegia else { return .notInUse }
        return (isCameraRecording ? isLastTakeSent : sendsCameraVideos) ? .byItself : .byHand
    }
}

extension CameraWords {
    static func storage(_ notice: StorageNotice) -> CameraNotice {
        let tone: CameraNotice.Tone =
            switch notice {
            case .driveDidNotOpen, .standardMissing: .bad
            case .secondStopped(_, _, _, let goesOn): goesOn ? .warning : .bad
            default: .warning
            }
        return CameraNotice(tone: tone, title: notice.title, detail: notice.detail)
    }

    static func earlier(_ notice: StorageNotice) -> CameraNotice {
        let words = notice.ofEarlierTake
        return CameraNotice(tone: .warning, title: words.title, detail: words.detail)
    }

    static let driveIsFree = CameraNotice(
        tone: .good, title: "File sull'SSD salvato", detail: "Ora lo puoi staccare.")

    static func logNotCopied(hasPhotos: Bool) -> CameraNotice {
        CameraNotice(
            tone: .warning, title: "Il Log è solo nell'app",
            detail: hasPhotos
                ? "La copia in galleria non è riuscita. La riprovo alla prossima apertura dell'app."
                : photosNeeded + " Poi lo copio da solo.")
    }

    /// At launch, after the app was closed while it recorded; `nil` = nothing
    /// to say. The file of the regia first: the others are of the same take.
    @MainActor
    static func afterCrash(
        _ recovered: [StoredRecording], lostOnDrive: [StoredRecording], _ model: AppModel
    ) -> String? {
        var parts: [String] = []
        if let last = recovered.last(where: \.kind.isForRegia) ?? recovered.last {
            let isLeftOut = model.isLeftOut(recordingID: last.recordingID)
            parts.append(self.recovered(last.originalName, isLeftOut: isLeftOut, usesRegia: model.usesRegia))
        }
        if let lost = lostOnDrive.compactMap(\.kind.drive).last {
            parts.append("Interrotto sull'SSD \(lost.driveName): \(lost.fileName).")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
