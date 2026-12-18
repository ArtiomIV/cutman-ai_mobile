// Writes small H.264 .mov files for the PhotoKit tests on the simulator
// (scripts/mac-test.sh adds them with `xcrun simctl addmedia`). The Mac has
// no ffmpeg: AVFoundation only.
//
//   swift scripts/make-test-videos.swift <output-dir>
//
// Every file is named `cmfx-<n>-<run>.mov` (the tests find them by that
// prefix) and the output dir gets `manifest.tsv`: one line per file with
// name, size in bytes and sha256 (lowercase hex). The frames are noise, so
// the files do not compress to nothing and span several test parts.
import AVFoundation
import CryptoKit
import Foundation

struct Spec {
    let width: Int
    let height: Int
    let frames: Int
}

// Different sizes: one small, one medium, one a bit larger (all well under
// a few MB, the simulator's library is shared by every run).
let specs = [
    Spec(width: 160, height: 120, frames: 15),
    Spec(width: 320, height: 240, frames: 30),
    Spec(width: 480, height: 360, frames: 45),
]

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-test-videos.swift <output-dir>\n".utf8))
    exit(2)
}
let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
let run = String(UInt32(Date().timeIntervalSince1970) % 1_000_000)

/// xorshift64*: deterministic noise without Foundation's random.
struct Noise {
    var state: UInt64
    mutating func next() -> UInt64 {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 2_685_821_657_736_338_717
    }
}

func write(_ spec: Spec, to url: URL, seed: UInt64) throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: spec.width,
            AVVideoHeightKey: spec.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000],
        ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: spec.width,
            kCVPixelBufferHeightKey as String: spec.height,
        ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)
    var noise = Noise(state: seed | 1)
    for frame in 0..<spec.frames {
        while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.01) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        guard let buffer else { throw CocoaError(.fileWriteUnknown) }
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt64.self)
        let words = CVPixelBufferGetBytesPerRow(buffer) * spec.height / 8
        for i in 0..<words { base[i] = noise.next() }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
}

var manifest = ""
for (n, spec) in specs.enumerated() {
    let name = "cmfx-\(n)-\(run).mov"
    let url = outputDir.appendingPathComponent(name)
    try write(spec, to: url, seed: UInt64(n + 1) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(run)!)
    let data = try Data(contentsOf: url)
    let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    manifest += "\(name)\t\(data.count)\t\(hex)\n"
}
try Data(manifest.utf8).write(to: outputDir.appendingPathComponent("manifest.tsv"))
print(manifest, terminator: "")
