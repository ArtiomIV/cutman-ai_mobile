import Foundation

/// The files of the next take, decided before it starts from «Formato», «File»
/// and what is connected.
public struct TakePlan: Sendable, Equatable {
    /// The Standard on the phone. Whether the regia gets it now, later by hand
    /// or never is not decided here.
    public struct Main: Sendable, Equatable {
        public var galleryCopy: Bool

        public init(galleryCopy: Bool) { self.galleryCopy = galleryCopy }
    }

    /// The other file, or the only one.
    public struct Second: Sendable, Equatable {
        public enum Place: Sendable, Equatable {
            /// Then to the gallery.
            case phone
            case drive(id: String, name: String)
        }

        public var format: FileFormat
        public var place: Place

        public var isOnDrive: Bool { place != .phone }

        public init(format: FileFormat, place: Place) {
            self.format = format
            self.place = place
        }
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

    /// - Parameters:
    ///   - drives: those connected now.
    ///   - busy: the ids of those that do not answer.
    ///   - notWritable: of those that refuse every file.
    ///   - speeds: of those that were measured.
    public init(
        format wanted: FileFormat, target: SaveTarget, now: SaveConditions, drives: [ExternalDrive] = [],
        busy: Set<String> = [], notWritable: Set<String> = [], speeds: [String: DriveSpeed] = [:],
        access: DriveAccess = .granted, mode: Mode = TakePlan.defaultMode
    ) {
        var format = wanted
        var target = target
        // Not sent by itself, it is picked in the gallery.
        let forRegia = now.regia == .notInUse ? nil : Main(galleryCopy: now.regia == .byHand)
        if let why = SaveRules.refusal(format, now) {
            format = SaveRules.instead(of: format, now)
            notice = .formatChanged(from: wanted, to: format, why: why)
        }
        if case .drive(let id, _) = target {
            let drive = drives.first { $0.id == id }
            let unready: StorageNotice.Unready? =
                if access != .granted {
                    .notAllowed
                } else if drive == nil {
                    .missing
                } else if busy.contains(id) {
                    .busy
                } else if notWritable.contains(id) {
                    .notWritable
                } else {
                    drive?.fitness == .full ? .full : nil
                }
            if let drive, unready == nil {
                if let why = SaveRules.refusal(format, on: speeds[id], now) {
                    format = SaveRules.instead(of: format, now)
                    notice = .tooSlowForProRes(why, instead: format)
                }
                second = Second(format: format, place: .drive(id: id, name: drive.name))
                main = forRegia
            } else if forRegia != nil {
                main = forRegia
                notice = .driveNotReady(
                    unready ?? .missing, then: now.regia == .byItself ? .regia : .gallery(.standard))
                return
            } else {
                // Never a take that goes nowhere.
                if SaveRules.refusal(.gallery, for: format, now) != nil { format = SaveRules.instead(of: format, now) }
                target = .gallery
                notice = .driveNotReady(unready ?? .missing, then: .gallery(format))
            }
        }
        if second == nil {
            if let why = SaveRules.refusal(.gallery, for: format, now) {
                format = SaveRules.instead(of: format, now)
                notice = .formatChanged(from: wanted, to: format, why: why)
            }
            if target == .noCopy, SaveRules.refusal(target, for: format, now) != nil {
                target = .gallery
                notice = notice ?? .keptInGallery
            }
            if format == .standard {
                main = Main(galleryCopy: target == .gallery)
            } else {
                second = Second(format: format, place: .phone)
                main = forRegia
            }
        }
        if mode == .standardAfter, main != nil, second?.format.colour == .log {
            main = nil
            makesStandardAfter = true
        }
    }
}

/// Bytes per minute of each format: measured, asked of the encoder, or
/// estimated.
public struct FormatRates: Sendable, Equatable {
    private var nominal: Int64
    /// Of files of this size and rate, never one format for another.
    private var measured: [FileFormat: Int64]
    private var resolution: VideoResolution
    private var fps: Int
    private var share: Double

    /// - Parameters:
    ///   - nominal: of the Standard, see `CameraController.estimate`. The 10
    ///     bit ones count for twice that, on the safe side.
    ///   - share: of the frame that is written (`VideoShape`): the estimates
    ///     weigh in proportion.
    ///   - measured: believed as far as `MeasuredRate.bounded` says.
    public init(
        nominal: Int64, measured: [FileFormat: Int64] = [:], resolution: VideoResolution, fps: Int, share: Double = 1
    ) {
        self.nominal = Int64(Double(nominal) * share)
        self.share = share
        self.measured = measured
        self.resolution = resolution
        self.fps = fps
    }

    public subscript(_ format: FileFormat) -> Int64 {
        if case .proRes(let kind) = format.codec {
            return MeasuredRate.bounded(
                measured[format], nominal: Int64(DriveSpeed.proRes(kind, resolution, fps: fps) * 60 * share))
        }
        if let megabits = format.megabits {
            // What was asked: a still picture that weighed less says nothing
            // of the next one.
            let asked = Int64(megabits) * 1_000_000 / 8 * 60
            return max(asked, MeasuredRate.bounded(measured[format], nominal: asked))
        }
        return MeasuredRate.bounded(measured[format], nominal: format.isOriginal ? nominal * 2 : nominal)
    }
}

extension TakePlan {
    /// A drive holds the start: there is no other file.
    var waitsForDrive: Bool { main == nil && second?.isOnDrive == true }

    /// The phone's space, all the files of the take counted.
    /// - Parameter stopped: the second file has: it asks only for the copy of
    ///   what it wrote.
    public func phoneSpace(freeBytes: Int64, rates: FormatRates, stopped: SecondFile.Stop? = nil) -> SpaceBudget {
        var budget = SpaceBudget(freeBytes: freeBytes, writtenPerMinute: 0, neededLaterPerMinute: 0)
        func add(_ rate: Int64, copies: Int64) {
            budget.writtenPerMinute += rate
            budget.neededLaterPerMinute += rate * copies
        }
        // Its parts to send, and the gallery's.
        if let main { add(rates[.standard], copies: main.galleryCopy ? 2 : 1) }
        if let second, !second.isOnDrive {
            if let stopped {
                budget.freeBytes -= Int64(Double(rates[second.format]) * stopped.seconds / 60)
            } else {
                add(rates[second.format], copies: 1)
            }
        }
        // The Standard itself and its parts to send.
        if makesStandardAfter { budget.neededLaterPerMinute += rates[.standard] * 2 }
        return budget
    }

    /// The drive's; `nil` when nothing goes there, or its space is not known.
    public func driveSpace(of drive: ExternalDrive?, rates: FormatRates) -> SpaceBudget? {
        guard let second, second.isOnDrive, let free = drive?.freeBytes else { return nil }
        return SpaceBudget(freeBytes: free, writtenPerMinute: rates[second.format], neededLaterPerMinute: 0)
    }
}

extension TakePlan {
    /// ProRes on the phone fills it in minutes: they are shown in yellow.
    public var hasProResOnPhone: Bool { second.map { !$0.isOnDrive && $0.format.isProRes } ?? false }
}
