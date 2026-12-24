import Foundation

/// The files of the next take, decided before it starts from «Salva», «Dove
/// salvare» and what is connected.
public struct TakePlan: Sendable, Equatable {
    /// The Standard on the phone: for the regia, or for the gallery alone.
    public struct Main: Sendable, Equatable {
        public var isForRegia: Bool
        public var galleryCopy: Bool
    }

    /// The other file, or the only one.
    public struct Second: Sendable, Equatable {
        public enum Place: Sendable, Equatable {
            /// Then to the gallery.
            case phone
            case drive(id: String, name: String)
        }

        public var format: SaveFormat
        public var place: Place

        public var isOnDrive: Bool { place != .phone }
    }

    /// When the Standard for the regia is written, if a Log is kept too.
    public enum Mode: String, Sendable {
        /// Two files at the same time.
        case together
        /// Only the Log during the take; for a phone that cannot do both.
        case standardAfter
    }

    /// To change after the measures on the phone (T16.28.A): nothing else
    /// depends on it.
    public static let defaultMode = Mode.together

    public private(set) var main: Main?
    public private(set) var second: Second?
    /// `second` is recorded alone, and the Standard comes from it.
    public private(set) var makesStandardAfter = false
    /// Why this is not what the settings say; to show before recording.
    public private(set) var notice: StorageNotice?

    /// - Parameter drives: those connected now.
    public init(
        format wanted: SaveFormat, target: SaveTarget, now: SaveConditions, drives: [ExternalDrive] = [],
        access: DriveAccess = .granted, mode: Mode = TakePlan.defaultMode
    ) {
        var format = wanted
        var target = target
        if SaveRules.refusal(format, now) != nil {
            format = format == .logProRes && now.hasLog ? .log : .standard
            notice = .formatChanged(from: wanted, to: format)
        }
        if case .drive(let id, _) = target {
            let drive = drives.first { $0.id == id }
            let unready: StorageNotice.Unready? =
                access != .granted ? .notAllowed : drive == nil ? .missing : drive?.fitness == .full ? .full : nil
            if let drive, unready == nil {
                second = Second(format: format, place: .drive(id: id, name: drive.name))
                main = now.usesRegia ? Main(isForRegia: true, galleryCopy: false) : nil
            } else if now.usesRegia {
                main = Main(isForRegia: true, galleryCopy: false)
                notice = .driveNotReady(unready ?? .missing, then: .regia)
                return
            } else {
                // Never a take that goes nowhere.
                if format == .logProRes { format = .log }
                target = .gallery
                notice = .driveNotReady(unready ?? .missing, then: .gallery(format))
            }
        }
        if second == nil {
            if format == .logProRes {
                format = .log
                notice = .formatChanged(from: .logProRes, to: .log)
            }
            if target == .noCopy, SaveRules.refusal(target, for: format, now) != nil {
                target = .gallery
                notice = notice ?? .keptInGallery
            }
            if format == .standard {
                main = Main(isForRegia: now.usesRegia, galleryCopy: target == .gallery)
            } else {
                second = Second(format: format, place: .phone)
                main = now.usesRegia ? Main(isForRegia: true, galleryCopy: false) : nil
            }
        }
        if mode == .standardAfter, main != nil, second?.format.isLog == true {
            main = nil
            makesStandardAfter = true
        }
    }
}

/// Bytes per minute of each format, measured or estimated.
public struct FormatRates: Sendable, Equatable {
    public var standard: Int64
    public var log: Int64
    public var logProRes: Int64

    /// - Parameters:
    ///   - standard: see `CameraController.estimate`.
    ///   - log: measured; without a measure twice the Standard, on the safe
    ///     side.
    public init(standard: Int64, log: Int64? = nil, resolution: VideoResolution, fps: Int) {
        self.standard = standard
        self.log = log ?? standard * 2
        logProRes = Int64(DriveSpeed.proRes(resolution, fps: fps) * 60)
    }

    public subscript(_ format: SaveFormat) -> Int64 {
        switch format {
        case .standard: standard
        case .log: log
        case .logProRes: logProRes
        }
    }
}

extension TakePlan {
    /// The phone's space, all the files of the take counted.
    public func phoneSpace(freeBytes: Int64, rates: FormatRates) -> SpaceBudget {
        var budget = SpaceBudget(freeBytes: freeBytes, writtenPerMinute: 0, neededLaterPerMinute: 0)
        func add(_ rate: Int64, copies: Int64) {
            budget.writtenPerMinute += rate
            budget.neededLaterPerMinute += rate * copies
        }
        if let main { add(rates.standard, copies: (main.isForRegia ? 1 : 0) + (main.galleryCopy ? 1 : 0)) }
        if let second, !second.isOnDrive { add(rates[second.format], copies: 1) }
        // The Standard itself and its parts to send.
        if makesStandardAfter { budget.neededLaterPerMinute += rates.standard * 2 }
        return budget
    }

    /// The drive's; `nil` when nothing goes there, or its space is not known.
    public func driveSpace(of drive: ExternalDrive?, rates: FormatRates) -> SpaceBudget? {
        guard let second, second.isOnDrive, let free = drive?.freeBytes else { return nil }
        return SpaceBudget(freeBytes: free, writtenPerMinute: rates[second.format], neededLaterPerMinute: 0)
    }
}
