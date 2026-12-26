import Foundation

/// What a file of a take is for. One take may write two: the Standard for the
/// regia and the one the operator keeps.
public struct RecordingKind: Codable, Sendable, Equatable {
    public var format = FileFormat.standard
    /// The queue may take it, now or by hand: only a Standard made for the
    /// regia, on the phone.
    public var isForRegia = true
    /// The same for the files of one take.
    public var take: UUID?
    /// On an external drive, not on the phone.
    public var drive: DriveFile?
    /// The regia's file is made from this one after the stop.
    public var standard: StandardWork?

    public init(
        format: FileFormat = .standard, isForRegia: Bool = true, take: UUID? = nil, drive: DriveFile? = nil,
        standard: StandardWork? = nil
    ) {
        self.format = format
        self.isForRegia = isForRegia
        self.take = take
        self.drive = drive
        self.standard = standard
    }

    /// See `TolerantDecoding.swift`.
    public init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        format = saved.tolerant(.format, .standard)
        isForRegia = saved.tolerant(.isForRegia, false)
        take = saved.tolerant(.take, nil)
        drive = saved.tolerant(.drive, nil)
        standard = saved.tolerant(.standard, nil)
    }
}

/// A file on an external drive. The app deletes it only when the operator asks
/// (`DriveShelf`).
public struct DriveFile: Codable, Sendable, Equatable {
    public var driveName: String
    /// As iOS called it: `IMG_0012.MOV`.
    public var fileName: String
    /// To find it again after the app was closed; `nil` until it exists.
    var bookmark: Data?

    public init(driveName: String, fileName: String) {
        self.driveName = driveName
        self.fileName = fileName
    }
}

/// The Standard still to make from a Log file, with the colours of when it was
/// recorded.
public struct StandardWork: Codable, Sendable, Equatable {
    /// `nil` = none, or «LUT nel video» off.
    public var lutID: String?
    public var lutIntensity: Float
    /// Bytes per minute of a Standard recorded live.
    public var bytesPerMinute: Int64
    /// The recordings the finished files become; empty until they are whole.
    var made: [UUID] = []

    public init(settings: CameraSettings, bytesPerMinute: Int64) {
        lutID = settings.lutInVideo ? settings.lutID : nil
        lutIntensity = settings.lutIntensity
        self.bytesPerMinute = bytesPerMinute
    }
}
