import AVFoundation
import Foundation
import Testing

@testable import CutmanCamera

/// The files of `FileFormat`, written by the real encoders and read again: what
/// they say of themselves is what is in them.
@Suite(.serialized, .timeLimit(.minutes(3))) struct FormatFilesTests {
    private struct Facts {
        var codec: CMVideoCodecType
        var tags: [String: Any]
        /// Of HEVC: 1 = Main, 2 = Main10. Of H.264: 100 = High.
        var profile: UInt8?
        func tag(_ key: CFString) -> String? { tags[key as String] as? String }
    }

    private func facts(_ url: URL) async throws -> Facts {
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        let description = try #require(try await track.load(.formatDescriptions).first)
        let tags = CMFormatDescriptionGetExtensions(description) as? [String: Any] ?? [:]
        let atoms = tags[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Any]
        let hevc = (atoms?["hvcC"] as? Data).map { $0[$0.startIndex + 1] & 0x1F }
        let h264 = (atoms?["avcC"] as? Data).map { $0[$0.startIndex + 1] }
        return Facts(codec: CMFormatDescriptionGetMediaSubType(description), tags: tags, profile: hevc ?? h264)
    }

    @Test(arguments: FileFormat.every) func whatTheFileSays(format: FileFormat) async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(format, usesRegia: false)
        #expect(await recorder.opened())
        try await stage.record(0..<10, recorder, isHDR: format.colour == .hdr)
        // On a busy Mac the file of the drive may close after the stop.
        _ = await recorder.finish().late?.end.value
        #expect(stage.store.forRegia.isEmpty, "without the regia there is one file")
        let found = try await facts(try stage.onDrive()[0])
        switch format.codec {
        case .hevc: #expect(found.codec == kCMVideoCodecType_HEVC && found.profile == (format.isOriginal ? 2 : 1))
        case .h264: #expect(found.codec == kCMVideoCodecType_H264 && found.profile == 100)
        case .proRes(let kind): #expect(found.codec == kind.type)
        }
        let primaries = found.tag(kCMFormatDescriptionExtension_ColorPrimaries)
        let transfer = found.tag(kCMFormatDescriptionExtension_TransferFunction)
        let matrix = found.tag(kCMFormatDescriptionExtension_YCbCrMatrix)
        switch format.colour {
        case .rec709:
            #expect(primaries == kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String)
            #expect(transfer == kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
            #expect(matrix == kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 as String)
        case .hdr:
            #expect(primaries == kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
            #expect(transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            #expect(matrix == kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 as String)
        case .log:
            #expect(primaries == kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
            #expect(transfer == nil, "Log is not a curve to show it with")
            if #available(macOS 14.2, iOS 17.2, *) {
                #expect(
                    found.tag(kCMFormatDescriptionExtension_LogTransferFunction)
                        == kCMFormatDescriptionLogTransferFunction_AppleLog as String)
            }
        }
    }

    private func write(_ frames: [CVPixelBuffer], count: Int, _ format: FileFormat, to url: URL) async throws -> RecordedFile {
        let writer = try MovieWriter(
            url: url,
            format: .init(
                width: CVPixelBufferGetWidth(frames[0]), height: CVPixelBufferGetHeight(frames[0]), fps: 30, rotation: 0,
                content: format))
        for index in 0..<count {
            while !writer.isReady { try await Task.sleep(for: .milliseconds(2)) }
            try writer.append(frames[index % frames.count], at: CMTime(value: CMTimeValue(index), timescale: 30))
        }
        return try await writer.finish()
    }

    private func temporary() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("format-\(UUID().uuidString).mov")
    }

    /// The codes of the camera, not converted on the way: the light of the
    /// middle of the frame, read again in 10 bit.
    @Test(arguments: FileFormat.every.filter(\.isOriginal)) func theFrameIsWrittenAsItIs(format: FileFormat) async throws {
        let url = temporary()
        defer { try? FileManager.default.removeItem(at: url) }
        let value: Float = 0.6
        let source = try format.colour == .hdr ? hlgFrame([value, value, value]) : logFrame([value, value, value])
        _ = try await write([source], count: 10, format, to: url)
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
            ])
        reader.add(output)
        reader.startReading()
        let picture = try #require(output.copyNextSampleBuffer().flatMap(CMSampleBufferGetImageBuffer))
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0) / 2
        let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(picture, 0)).assumingMemoryBound(to: UInt16.self)
        let code = Int(luma[180 * row + 320] >> 6)
        #expect(abs(code - Int((value * 876 + 64).rounded())) <= 3, "\(code)")
        reader.cancelReading()
    }

    /// Frames of noise: the heaviest picture there is.
    private func noise(_ count: Int) throws -> [CVPixelBuffer] {
        try (0..<count).map { _ in
            let buffer = try frame([0.5, 0.5, 0.5])
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
            let length = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * CVPixelBufferGetHeightOfPlane(buffer, 0)
            for i in 0..<length { luma[i] = UInt8.random(in: 40...200) }
            return buffer
        }
    }

    /// The minutes on the page are counted from it.
    @Test(arguments: [VideoCodec.hevc, .h264], [4, 10]) func theSizeIsWhatWasAsked(codec: VideoCodec, megabits: Int) async throws {
        let url = temporary()
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try await write(noise(8), count: 180, FileFormat(codec, .rec709, megabits: megabits), to: url)
        let real = Double(file.bytes) * 8 / file.seconds / 1e6
        #expect((0.6...1.4).contains(real / Double(megabits)), "\(real) Mb/s, not \(megabits)")
    }

    @Test func theKindsOfProResWeighMoreAndMore() async throws {
        let frames = try noise(4)
        var sizes: [Int64] = []
        for kind in ProResKind.allCases {
            let url = temporary()
            defer { try? FileManager.default.removeItem(at: url) }
            sizes.append(try await write(frames, count: 30, FileFormat(.proRes(kind), .rec709), to: url).bytes)
        }
        #expect(sizes == sizes.sorted() && Set(sizes).count == 4, "\(sizes)")
    }

    /// The encoders of this machine: a Mac has them all.
    @Test func theCodecsAreAsked() { #expect(Encoders.families() == Set(CodecFamily.allCases)) }
}
