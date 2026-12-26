import CutmanAppModel
import CutmanCamera
import Foundation

/// What the top bar says of the files of a take: the one that runs, or the
/// next. Nothing for a Standard on the phone.
struct TakeSigns: Equatable {
    struct Drive: Equatable {
        /// How long it lasts, or what is wrong with it.
        var text: String
        var spoken: String
        var isTrouble = false
    }

    /// The operator's file, when it is not a Standard.
    var badge: FileFormat?
    /// It has stopped by itself; the take goes on.
    var isBadgeOff = false
    var drive: Drive?
    /// Of the phone; `nil` = not to be shown.
    var minutes: Int?
    /// ProRes on the phone: they go fast.
    var areMinutesShort = false

    var hasFiles: Bool { badge != nil || drive != nil }

    /// - Parameters:
    ///   - stop: how the second file of the take that runs ended.
    ///   - isDriveShut: it did not open for the last start.
    ///   - free: of the drive.
    ///   - minutes: until the take must stop, `CameraController.minutesLeft`.
    ///   - isRoomy: the phone's are shown also when there are many.
    init(
        _ plan: TakePlan, stop: SecondFile.StopCause? = nil, isDriveShut: Bool = false, driveMinutes: Int? = nil,
        free: Int64? = nil, minutes: Int?, space: SpaceBudget.Level, isRoomy: Bool
    ) {
        if let second = plan.second, second.format != .standard { badge = second.format }
        areMinutesShort = plan.hasProResOnPhone
        isBadgeOff = stop != nil
        let isOnDrive = plan.second?.isOnDrive == true
        var isPhoneShorter = true
        if case .driveNotReady(let why, _) = plan.notice {
            drive = Self.trouble(why)
        } else if isOnDrive, let stop {
            drive = Self.trouble(stop)
        } else if isOnDrive {
            drive =
                isDriveShut
                ? Self.trouble(String(localized: "Non si apre")) : Self.left(driveMinutes, free: free)
            // The phone writes nothing: the minutes are the drive's.
            if plan.main == nil, !plan.makesStandardAfter { return }
            isPhoneShorter = driveMinutes.map { (minutes ?? .max) < $0 } ?? true
        }
        // A phone with little space is never hidden by its drive.
        if space != .enough || isPhoneShorter && (isRoomy || hasFiles) { self.minutes = minutes }
    }

    private static func left(_ minutes: Int?, free: Int64?) -> Drive {
        if let minutes {
            return Drive(
                text: CameraWords.minutes(minutes), spoken: String(localized: "Supporto. \(CameraWords.minutesSpoken(minutes))"),
                isTrouble: Double(minutes) <= SpaceBudget.warningMinutes)
        }
        let text = free.map(ScreenFormat.bytes) ?? String(localized: "Supporto")
        return Drive(text: text, spoken: free == nil
                ? String(localized: "Supporto collegato") : String(localized: "Supporto, \(text) liberi"))
    }

    private static func trouble(_ text: String) -> Drive {
        Drive(text: text, spoken: String(localized: "Supporto: \(text.lowercased())"), isTrouble: true)
    }

    private static func trouble(_ why: StorageNotice.Unready) -> Drive {
        let text =
            switch why {
            case .missing: String(localized: "Scollegato")
            case .full: String(localized: "Pieno")
            case .notAllowed: String(localized: "Senza permesso")
            case .busy: String(localized: "Non risponde")
            case .notWritable: String(localized: "Non scrivibile")
            }
        return trouble(text)
    }

    private static func trouble(_ why: SecondFile.StopCause) -> Drive {
        let text =
            switch why {
            case .disconnected: String(localized: "Scollegato")
            case .full: String(localized: "Pieno")
            case .tooSlow: String(localized: "Troppo lento")
            case .phoneTooSlow, .failed: String(localized: "Fermo")
            }
        return trouble(text)
    }
}

extension TakeSigns {
    @MainActor
    init(_ controller: CameraController, isRoomy: Bool) {
        let storage = controller.storage
        let isRunning = controller.state == .recording || controller.state == .opening
        var stop: SecondFile.StopCause?
        if isRunning, case .secondStopped(let cause, _, _, _) = storage.takeNotice { stop = cause }
        self.init(
            isRunning ? storage.takePlan ?? controller.nextPlan : controller.nextPlan, stop: stop,
            isDriveShut: storage.isDriveShut, driveMinutes: controller.driveMinutesLeft,
            free: storage.drive?.freeBytes, minutes: controller.minutesLeft, space: controller.space, isRoomy: isRoomy)
    }
}
