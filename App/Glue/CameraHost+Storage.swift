import CutmanAppModel
import CutmanCamera
import Foundation

/// «File» inside the app: what a drive did, on the screen,
/// and the files cut on it.
extension CameraHost {
    /// What was said already.
    struct StorageSeen {
        var take: StorageNotice?
        var earlier: StorageNotice?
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
                tone: .good, title: String(localized: "Video recuperato sul supporto"),
                detail: String(localized: "Si era interrotto: \(last.fileName), su \(last.driveName).")))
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
        let word = controller?.storage.driveWord
        let isFree = word == .savedAndFree || word == .free
        guard isDrive || isFree else { return nil }
        var notice = isDrive ? CameraWords.storage(.driveDidNotOpen) : .notStarted
        if isFree { notice.detail? += " " + String(localized: "Il supporto lo puoi staccare.") }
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
        seenStorage = StorageSeen(take: storage.takeNotice, earlier: storage.earlierNotice)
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
        // Every start may be of a take that writes on the drive. One that
        // failed has its own notice, `notStartedNotice`.
        guard !isStarting, controller?.startFailed == false, let word = storage.takeDriveWord() else { return }
        tellNext(CameraWords.drive(word))
    }

    /// A take begins: that the drive is free may not be true any more.
    func keepDriveNews() {
        guard let storage = controller?.storage else { return }
        // Read with the reason of the start that failed.
        if controller?.startFailed == true { _ = storage.takeDriveWord() }
        for word in [DriveWord.savedAndFree, .free] where waitingNotices.contains(CameraWords.drive(word)) {
            waitingNotices.removeAll { $0 == CameraWords.drive(word) }
            storage.putBack(word)
        }
    }

    // MARK: - The last take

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
        if closed.files > 0, isLastTakeOnlyOnDrive {
            notice = CameraNotice(
                tone: .good, title: String(localized: "Video salvato"), detail: String(localized: "\(CameraWords.length(closed.seconds)) · sul supporto"))
        }
        return notice
    }

    /// On the card of a recording something else ended.
    func cutText(_ closed: ClosedRecording) -> String {
        // First: with nothing safe on the drive there is no file, and the
        // reason is not that the recording was too short.
        if isLastTakeOnlyOnDrive, closingNotice == nil, case .secondStopped? = controller?.storage.takeNotice,
            let stop = controller?.storage.takeNotice
        {
            return CameraWords.storage(stop).spoken
        }
        guard closed.files > 0, isLastTakeOnlyOnDrive, let storage = controller?.storage else {
            let text = CameraWords.cutText(
                closed, connection: connectionForLastTake, isHot: isTooHotToSend, copy: hasPhotos)
            return closingNotice == nil ? text : text + " " + CameraWords.doNotUnplug
        }
        if let closing = storage.closingNotice { return CameraWords.storage(closing).spoken }
        return String(localized: "Il video di \(CameraWords.length(closed.seconds)) è salvo sul supporto.")
    }

    /// The copies of a recording were tried.
    func copyNotice(leftOut: Bool, failed: [UUID]) -> CameraNotice? {
        let missing = failed.compactMap { parts.store?.recording($0)?.kind }
        let standards = Set((parts.store?.forRegia ?? []).compactMap(\.kind.take))
        // The other file of the same recording is where it must be.
        if let first = missing.first, missing.allSatisfy({ !$0.isForRegia && $0.take.map(standards.contains) == true }) {
            return CameraWords.notCopied(first.format, hasPhotos: hasPhotos)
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

    static func drive(_ word: DriveWord) -> CameraNotice {
        switch word {
        case .doNotUnplug: storage(.stillWriting)
        case .savedAndFree: CameraNotice(tone: .good, title: String(localized: "File sul supporto salvato"), detail: String(localized: "Ora lo puoi staccare."))
        case .free: CameraNotice(tone: .good, title: String(localized: "Ora puoi staccare il supporto"))
        }
    }

    /// Added to what takes the place of `drive(.doNotUnplug)`.
    static let doNotUnplug = String(localized: "Non staccare il supporto: sta ancora scrivendo.")

    static func notCopied(_ format: FileFormat, hasPhotos: Bool) -> CameraNotice {
        CameraNotice(
            tone: .warning, title: String(localized: "Il file \(format.name) è solo nell'app"),
            detail: hasPhotos
                ? String(localized: "La copia in galleria non è riuscita. La riprovo alla prossima apertura dell'app.")
                : photosNeededThenCopied)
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
            parts.append(String(localized: "Interrotto sul supporto \(lost.driveName): \(lost.fileName)."))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
