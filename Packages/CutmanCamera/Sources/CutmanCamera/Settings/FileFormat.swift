import Foundation

/// The light of the pictures in a file.
public enum VideoColour: String, Codable, Sendable, CaseIterable {
    /// 8 bit, with the LUT when «LUT nel video» is on.
    case rec709
    /// HLG BT.2020, 10 bit, never a LUT.
    case hdr
    /// Apple Log, 10 bit, never a LUT.
    case log

    public var name: String {
        switch self {
        case .rec709: "Rec.709"
        case .hdr: "HDR"
        case .log: "Log"
        }
    }
}

/// Apple ProRes 422, from the lightest.
public enum ProResKind: String, Codable, Sendable, CaseIterable {
    case proxy, lt
    case plain = "422"
    case hq

    /// «HQ».
    public var name: String {
        switch self {
        case .proxy: "Proxy"
        case .lt: "LT"
        case .plain: "422"
        case .hq: "HQ"
        }
    }
}

public enum VideoCodec: Hashable, Sendable {
    case hevc, h264
    case proRes(ProResKind)

    public var isProRes: Bool { if case .proRes = self { true } else { false } }

    public var name: String {
        switch self {
        case .hevc: "HEVC"
        case .h264: "H.264"
        case .proRes(let kind): "ProRes \(kind.name)"
        }
    }

    /// «ProRes», of whatever kind.
    public var family: CodecFamily {
        switch self {
        case .hevc: .hevc
        case .h264: .h264
        case .proRes: .proRes
        }
    }
}

/// What the operator chooses first, and what an iPhone has or has not.
public enum CodecFamily: String, Codable, Sendable, CaseIterable {
    case hevc, h264, proRes

    public var name: String {
        switch self {
        case .hevc: "HEVC"
        case .h264: "H.264"
        case .proRes: "ProRes"
        }
    }
}

/// What a file of a take is made of. Written down as one word, the same for
/// the files, the measured rates and the notes on failures.
public struct FileFormat: Hashable, Sendable {
    public let codec: VideoCodec
    public let colour: VideoColour
    /// Millions of bits a second; `nil` = what the app gives, or ProRes, which
    /// decides by itself.
    public let megabits: Int?

    public init(_ codec: VideoCodec, _ colour: VideoColour, megabits: Int? = nil) {
        self.codec = codec
        // Neither 10 bit nor these colours, in the files every player opens.
        self.colour = codec == .h264 ? .rec709 : colour
        self.megabits = codec.isProRes ? nil : megabits
    }

    /// The one the regia gets.
    public static let standard = FileFormat(.hevc, .rec709)
    public static let log = FileFormat(.hevc, .log)
    public static let logProRes = FileFormat(.proRes(.hq), .log)

    /// The frame of the camera goes in as it is: never a LUT.
    public var isOriginal: Bool { colour != .rec709 }
    public var isProRes: Bool { codec.isProRes }

    /// The same picture for a place or a phone that does not take ProRes.
    var withoutProRes: FileFormat { isProRes ? FileFormat(.hevc, colour) : self }

    /// «Log», «HEVC HDR», «ProRes LT Log».
    public var name: String {
        switch self {
        case .standard: "Standard"
        case .log: "Log"
        case .logProRes: "Log ProRes"
        default: colour == .rec709 ? codec.name : "\(codec.name) \(colour.name)"
        }
    }

    /// «HEVC HDR 60 Mb/s».
    public var fullName: String { ([name] + (megabits.map { ["\($0) Mb/s"] } ?? [])).joined(separator: " ") }

    /// «HEVC · Log»: also for one that has a name of its own.
    public var parts: String { self == .standard ? name : "\(codec.name) · \(colour.name)" }

    /// At the end of a file's name, so that it is never taken for the
    /// Standard of the same take.
    var suffix: String {
        switch (codec, colour) {
        case (_, .log): "_LOG"
        case (_, .hdr): "_HDR"
        case (.h264, _): "_H264"  // not translated: in the name of a file
        case (.proRes, _): "_PRORES"
        case (.hevc, _): self == .standard ? "" : "_HEVC"
        }
    }
}

extension FileFormat: Codable {
    /// «standard», «log» and «logProRes» as an older version wrote them, else
    /// «hevc-hdr-60», «proRes.lt-rec709».
    var id: String {
        switch self {
        case .standard: return "standard"  // not translated: saved
        case .log: return "log"  // not translated: saved
        case .logProRes: return "logProRes"  // not translated: saved
        default: break
        }
        let codec =
            if case .proRes(let kind) = codec { "\(CodecFamily.proRes.rawValue).\(kind.rawValue)" } else { codec.family.rawValue }
        return (["\(codec)", colour.rawValue] + (megabits.map { ["\($0)"] } ?? [])).joined(separator: "-")
    }

    init?(id: String) {
        if let known = [Self.standard, .log, .logProRes].first(where: { $0.id == id }) {
            self = known
            return
        }
        let parts = id.split(separator: "-").map(String.init)
        guard (2...3).contains(parts.count), let colour = VideoColour(rawValue: parts[1]) else { return nil }
        let words = parts[0].split(separator: ".").map(String.init)
        let codec: VideoCodec
        switch words.first.flatMap(CodecFamily.init(rawValue:)) {
        case .hevc where words.count == 1: codec = .hevc
        case .h264 where words.count == 1: codec = .h264
        case .proRes:
            guard words.count == 2, let kind = ProResKind(rawValue: words[1]) else { return nil }
            codec = .proRes(kind)
        default: return nil
        }
        let megabits = parts.count == 3 ? Int(parts[2]) : nil
        guard parts.count == 2 || megabits.map({ $0 > 0 }) == true else { return nil }
        self.init(codec, colour, megabits: megabits)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let word = try container.decode(String.self)
        guard let format = FileFormat(id: word) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: word)
        }
        self = format
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(id)
    }
}
