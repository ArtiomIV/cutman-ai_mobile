import AVFoundation
import Foundation
import Testing
import VideoToolbox

@testable import CutmanCamera

struct FileFormatTests {
    @Test func whatGoesWithWhat() {
        for colour in VideoColour.allCases {
            #expect(FileFormat(.h264, colour).colour == .rec709)
            #expect(FileFormat(.proRes(.lt), colour, megabits: 60).megabits == nil)
        }
        #expect(FileFormat.every.filter(\.isOriginal).allSatisfy { $0.colour != .rec709 })
        #expect(Set(FileFormat.every).count == FileFormat.every.count)
    }

    @Test func theNames() {
        let custom = FileFormat(.proRes(.lt), .log)
        #expect([FileFormat.standard, .log, .logProRes].map(\.name) == ["Standard", "Log", "Log ProRes"])
        #expect(custom.name == "ProRes LT Log" && FileFormat.hdr.name == "HEVC HDR" && FileFormat.h264.name == "H.264")
        #expect(FileFormat.h264.fullName == "H.264 30 Mb/s" && FileFormat.log.fullName == "Log")
        #expect(FileFormat.log.parts == "HEVC · Log" && FileFormat.logProRes.parts == "ProRes HQ · Log")
        #expect(FileFormat.standard.parts == "Standard" && FileFormat.h264.parts == "H.264 · Rec.709")
    }

    /// Never the name of the Standard of the same take.
    @Test func theNameOfTheFile() {
        let names = FileFormat.every.map {
            ($0, RecordingStore.name(Date(timeIntervalSince1970: 0), timeZone: .gmt, suffix: $0.suffix))
        }
        for (format, name) in names { #expect((name == "CUT_19700101_000000.MOV") == (format == .standard), "\(name)") }
        #expect(FileFormat.log.suffix == "_LOG" && FileFormat.logProRes.suffix == "_LOG")
    }

    // MARK: - Written down

    private struct Old: Codable, Equatable { var format: Word }
    /// As the version before «Personalizzato» knew it.
    private enum Word: String, Codable { case standard, log, logProRes }

    @Test func oneWord() throws {
        for format in FileFormat.every {
            #expect(FileFormat(id: format.id) == format, "\(format.id)")
            #expect(try JSONDecoder().decode([FileFormat].self, from: JSONEncoder().encode([format])) == [format])
        }
        // Read by both versions.
        for (word, format) in [(Word.standard, FileFormat.standard), (.log, .log), (.logProRes, .logProRes)] {
            #expect(format.id == word.rawValue && FileFormat(id: word.rawValue) == format)
        }
        for wrong in ["", "raw", "hevc", "proRes-log", "proRes.xq-log", "hevc-hdr-x", "hevc-hdr-0", "hevc-hdr-1-2", "hevc.1-hdr"] {
            #expect(FileFormat(id: wrong) == nil, "\(wrong)")
        }
    }

    /// A file of a later version is not for the regia, whatever it is.
    @Test func aRecordingOfAnotherVersion() throws {
        let kind = RecordingKind(format: FileFormat(.proRes(.lt), .hdr), isForRegia: false, take: UUID())
        #expect(try JSONDecoder().decode(RecordingKind.self, from: JSONEncoder().encode(kind)) == kind)
        let later = try JSONDecoder().decode(RecordingKind.self, from: Data(#"{"format":"av1-hdr","isForRegia":false}"#.utf8))
        #expect(later.format == .standard && !later.isForRegia)
    }

    /// What the version before this one reads of the settings of now.
    private struct OldSettings: Decodable {
        var saveFormat: Word
        var wantedFPS: Int
        enum Keys: String, CodingKey { case saveFormat, wantedFPS }
        init(from decoder: any Decoder) throws {
            let saved = try decoder.container(keyedBy: Keys.self)
            saveFormat = saved.tolerant(.saveFormat, .standard)
            wantedFPS = saved.tolerant(.wantedFPS, 30)
        }
    }

    @Test func theSettingsBothWays() throws {
        var settings = CameraSettings()
        #expect(settings.fileFormat == .standard)
        settings.wantedFPS = 60
        settings.saveFormat = .custom
        (settings.custom.codec, settings.custom.proRes, settings.custom.colour) = (.proRes, .lt, .hdr)
        settings.custom.megabits = 95
        let written = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(CameraSettings.self, from: written) == settings)
        #expect(settings.fileFormat == FileFormat(.proRes(.lt), .hdr))
        let old = try JSONDecoder().decode(OldSettings.self, from: written)
        #expect(old.saveFormat == .standard && old.wantedFPS == 60, "it loses only what it does not know")
        // What a version of today wrote.
        for word in ["standard", "log", "logProRes"] {
            let read = try JSONDecoder().decode(
                CameraSettings.self, from: Data(#"{"saveFormat":"\#(word)","wantedFPS":50}"#.utf8))
            #expect(read.fileFormat.id == word && read.wantedFPS == 50 && read.custom == CustomFormat())
        }
        // Numbers and words nobody can choose.
        let strange = try JSONDecoder().decode(
            CustomFormat.self, from: Data(#"{"codec":"h264","colour":"log","proRes":"xq","megabits":9000}"#.utf8))
        #expect(strange.file == FileFormat(.h264, .rec709, megabits: 200) && strange.proRes == .plain)
    }

    /// The bitrate under ProRes, the kind under HEVC: they are not changes.
    @Test func whatIsOfNoUseIsNotADifference() {
        var (one, other) = (CustomFormat(), CustomFormat())
        other.proRes = .hq
        #expect(one == other)
        (one.codec, other.codec, one.proRes) = (.proRes, .proRes, .hq)
        other.megabits = 200
        #expect(one == other)
        other.colour = .hdr
        #expect(one != other)
    }

    // MARK: - What is asked of the encoder

    private func settings(_ format: FileFormat, advice: [String: Any]? = nil) -> [String: Any] {
        MovieWriter.Format(width: 3840, height: 2160, fps: 30, rotation: 0, video: advice, content: format).videoSettings
    }

    /// An iPhone in HDR may advise other profiles than Main10, and what goes
    /// into the file for a screen in HDR.
    @Test(arguments: [kVTProfileLevel_HEVC_Main10_AutoLevel, kVTProfileLevel_HEVC_Main42210_AutoLevel].map { $0 as String })
    func theAdviceOfAnHDR(profile: String) {
        let ofHDR = [
            kVTCompressionPropertyKey_HDRMetadataInsertionMode, kVTCompressionPropertyKey_MasteringDisplayColorVolume,
            kVTCompressionPropertyKey_ContentLightLevelInfo, kVTCompressionPropertyKey_TransferFunction,
        ].map { $0 as String }
        var compression: [String: Any] = [AVVideoProfileLevelKey: profile, AVVideoAverageBitRateKey: 27_000_000]
        for key in ofHDR { compression[key] = "x" }
        let advice: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoCompressionPropertiesKey: compression,
        ]
        func asked(_ format: FileFormat) -> [String: Any] {
            settings(format, advice: advice)[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
        }
        for format in [FileFormat.standard, FileFormat(.hevc, .rec709, megabits: 60)] {
            #expect(asked(format)[AVVideoProfileLevelKey] as? String == kVTProfileLevel_HEVC_Main_AutoLevel as String)
        }
        #expect(asked(.standard)[AVVideoAverageBitRateKey] as? Int == 27_000_000, "the rest of the advice stays")
        for format in FileFormat.every where !format.isOriginal {
            #expect(ofHDR.allSatisfy { asked(format)[$0] == nil }, "\(format.id)")
        }
        #expect(asked(.hdr)[ofHDR[0]] as? String == "x")
    }

    @Test func theEncoderOfEveryFormat() throws {
        // iOS's advice for a session in 10 bit. Its quality is there only to
        // see that it never wins over a chosen rate.
        let advice: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoColorPropertiesKey: ["x": "y"],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 27_000_000, AVVideoQualityKey: 0.5,
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
            ] as [String: Any],
        ]
        let writer = try AVAssetWriter(
            outputURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov"),
            fileType: .mov)
        for format in FileFormat.every {
            for video in [nil, advice] {
                let asked = settings(format, advice: video)
                let compression = asked[AVVideoCompressionPropertiesKey] as? [String: Any]
                // Rate and quality together, which only this advice has: the same
                // Mac said yes in one run and no in the next.
                if compression?[AVVideoQualityKey] == nil {
                    #expect(writer.canApply(outputSettings: asked, forMediaType: .video), "\(format.id)")
                }
                let colours = asked[AVVideoColorPropertiesKey] as? [String: String]
                switch format.colour {
                case .rec709: #expect(colours?[AVVideoTransferFunctionKey] == AVVideoTransferFunction_ITU_R_709_2)
                case .hdr:
                    #expect(colours?[AVVideoTransferFunctionKey] == AVVideoTransferFunction_ITU_R_2100_HLG)
                    #expect(colours?[AVVideoColorPrimariesKey] == AVVideoColorPrimaries_ITU_R_2020)
                    #expect(colours?[AVVideoYCbCrMatrixKey] == AVVideoYCbCrMatrix_ITU_R_2020)
                case .log: #expect(colours == nil)
                }
                let profile = compression?[AVVideoProfileLevelKey] as? String
                switch format.codec {
                case .hevc:
                    let isDeep = profile == kVTProfileLevel_HEVC_Main10_AutoLevel as String
                    #expect(isDeep == format.isOriginal, "10 bit only where the frames have them")
                case .h264: #expect(profile == AVVideoProfileLevelH264HighAutoLevel)
                case .proRes(let kind): #expect(compression == nil && asked[AVVideoCodecKey] as? AVVideoCodecType == kind.av)
                }
                if let megabits = format.megabits {
                    #expect(compression?[AVVideoAverageBitRateKey] as? Int == megabits * 1_000_000)
                    #expect(compression?[AVVideoQualityKey] == nil)
                }
            }
        }
    }
}
