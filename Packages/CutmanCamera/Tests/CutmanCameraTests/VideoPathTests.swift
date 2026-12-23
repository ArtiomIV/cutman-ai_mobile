import AVFoundation
import Foundation
import Testing

@testable import CutmanCamera

/// A frame of one colour, as the camera delivers it.
private func frame(_ rgb: SIMD3<Float>, width: Int = 640, height: Int = 360) throws -> CVPixelBuffer {
    var made: CVPixelBuffer?
    let attributes: [CFString: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey: [String: Any](), kCVPixelBufferMetalCompatibilityKey: true,
    ]
    CVPixelBufferCreate(
        nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes as CFDictionary, &made)
    let buffer = try #require(made)
    let y = rgb.x * 0.2126 + rgb.y * 0.7152 + rgb.z * 0.0722
    let bytes = [
        UInt8((y * 219 + 16).rounded()), UInt8(((rgb.z - y) / 1.8556 * 224 + 128).rounded()),
        UInt8(((rgb.x - y) / 1.5748 * 224 + 128).rounded()),
    ]
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    memset(
        CVPixelBufferGetBaseAddressOfPlane(buffer, 0), Int32(bytes[0]),
        CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * height)
    let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)).assumingMemoryBound(to: UInt8.self)
    let count = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * height / 2
    for i in stride(from: 0, to: count - 1, by: 2) {
        chroma[i] = bytes[1]
        chroma[i + 1] = bytes[2]
    }
    return buffer
}

private func color(of buffer: CVPixelBuffer, x: Int, y: Int) throws -> SIMD3<Float> {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
    let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)).assumingMemoryBound(to: UInt8.self)
    let l = (Float(luma[y * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) + x]) - 16) / 219
    let at = (y / 2) * CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) + (x / 2) * 2
    let cb = (Float(chroma[at]) - 128) / 224
    let cr = (Float(chroma[at + 1]) - 128) / 224
    return SIMD3(l + 1.5748 * cr, l - 0.187324 * cb - 0.468124 * cr, l + 1.8556 * cb)
}

/// A chart: `colours` in cells, row by row.
private func fill(_ buffer: CVPixelBuffer, columns: Int, colours: [SIMD3<Float>]) throws {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
    let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)).assumingMemoryBound(to: UInt8.self)
    let (width, height) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
    let (lumaRow, chromaRow) = (
        CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    )
    let rows = colours.count / columns
    for y in 0..<height {
        for x in 0..<width {
            let rgb = colours[min(y * rows / height, rows - 1) * columns + x * columns / width]
            let l = rgb.x * 0.2126 + rgb.y * 0.7152 + rgb.z * 0.0722
            luma[y * lumaRow + x] = UInt8((l * 219 + 16).rounded())
            guard x % 2 == 0, y % 2 == 0 else { continue }
            chroma[y / 2 * chromaRow + x] = UInt8(((rgb.z - l) / 1.8556 * 224 + 128).rounded())
            chroma[y / 2 * chromaRow + x + 1] = UInt8(((rgb.x - l) / 1.5748 * 224 + 128).rounded())
        }
    }
}

private let patches: [SIMD3<Float>] = [
    SIMD3(0, 0, 0), SIMD3(1, 1, 1), SIMD3(0.5, 0.5, 0.5), SIMD3(0.8, 0.6, 0.5), SIMD3(0.7, 0.2, 0.2),
    SIMD3(0.2, 0.6, 0.3), SIMD3(0.2, 0.3, 0.7), SIMD3(0.8, 0.7, 0.2),
]

private func temporary() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("cam-\(UUID().uuidString).mov")
}

@Suite(.serialized) struct VideoPathTests {
    @Test(arguments: BuiltInLUT.allCases) func theGPUGivesTheTablesColours(_ builtIn: BuiltInLUT) throws {
        let renderer = try LUTRenderer()
        let table = builtIn.table
        try renderer.setLUT(table)
        for patch in patches {
            let source = try frame(patch)
            let seen = try color(of: source, x: 10, y: 10)
            let output = try renderer.render(source)
            // Corners too: the last row and column are the ones a wrong grid misses.
            for (x, y) in [(0, 0), (639, 359), (321, 181)] {
                let difference = abs(try color(of: output, x: x, y: y) - table.color(for: seen)).max()
                #expect(difference <= 3.0 / 255, "\(builtIn) \(patch) at \(x),\(y): \(difference * 255)")
            }
        }
    }

    @Test func intensityAndNone() throws {
        let renderer = try LUTRenderer()
        let source = try frame(SIMD3(0.7, 0.2, 0.2))
        #expect(try renderer.render(source) === source)
        let table = BuiltInLUT.blackAndWhite.table
        try renderer.setLUT(table, intensity: 0.5)
        let seen = try color(of: source, x: 0, y: 0)
        let half = (seen + table.color(for: seen)) / 2
        #expect(abs(try color(of: renderer.render(source), x: 0, y: 0) - half).max() <= 3.0 / 255)
        try renderer.setLUT(nil)
        #expect(try renderer.render(source) === source)
    }

    /// 24 colours through the LUT, the encoder and back: what is in the file
    /// is what the table says (T16.18.C, measure 6).
    @Test func theFileKeepsTheColours() async throws {
        let colours: [SIMD3<Float>] = (0..<24).map { i in
            i < 6
                ? SIMD3(repeating: 0.05 + Float(i) * 0.18)
                : SIMD3([0.2, 0.5, 0.8][i % 3], [0.25, 0.55, 0.75][(i / 3) % 3], i < 15 ? 0.3 : 0.65)
        }
        let source = try frame(.zero, width: 1920, height: 1080)
        try fill(source, columns: 6, colours: colours)
        let renderer = try LUTRenderer()
        let table = BuiltInLUT.contrast.table
        try renderer.setLUT(table)
        let kept = ProcessInfo.processInfo.environment["CUTMAN_COLOUR_FILE"].map { URL(fileURLWithPath: $0) }
        let url = kept ?? temporary()
        defer { if kept == nil { try? FileManager.default.removeItem(at: url) } }
        if kept != nil { try? FileManager.default.removeItem(at: url) }
        let writer = try MovieWriter(url: url, format: .init(width: 1920, height: 1080, fps: 30, rotation: 0))
        let graded = try renderer.render(source)
        for i in 0..<90 {
            try await waitUntil { writer.isReady }
            try writer.append(graded, at: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        _ = try await writer.finish()

        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ])
        reader.add(output)
        #expect(reader.startReading())
        var last: CVPixelBuffer?
        while let sample = output.copyNextSampleBuffer() { last = CMSampleBufferGetImageBuffer(sample) ?? last }
        let read = try #require(last)
        for i in colours.indices {
            let (x, y) = (i % 6 * 320 + 160, i / 6 * 270 + 134)
            let wanted = table.color(for: try color(of: source, x: x, y: y))
            let difference = abs(try color(of: read, x: x, y: y) - wanted).max()
            #expect(difference <= 3.0 / 255, "colour \(i): \(difference * 255)")
        }
    }

    @Test(arguments: [0, 90, 180, 270]) func writesAMovie(rotation: Int) async throws {
        let url = temporary()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try MovieWriter(url: url, format: .init(width: 640, height: 360, fps: 30, rotation: rotation))
        try await write(writer, frames: 45)
        let file = try await writer.finish()
        #expect(file.frames + file.dropped == 45)
        #expect(file.dropped == 0)
        #expect(Swift.abs(file.seconds - 1.5) < 0.001)
        let asset = AVURLAsset(url: url)
        #expect(Swift.abs(try await asset.load(.duration).seconds - 1.5) < 0.05)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let shown = CGRect(origin: .zero, size: try await track.load(.naturalSize))
            .applying(try await track.load(.preferredTransform))
        #expect(shown.origin == .zero)
        #expect(shown.size == (rotation % 180 == 0 ? CGSize(width: 640, height: 360) : CGSize(width: 360, height: 640)))
        let description = try #require(try await track.load(.formatDescriptions).first)
        #expect(description.mediaSubType == .hevc)
        let matrix = description.extensions[.yCbCrMatrix]
        #expect(matrix == .yCbCrMatrix(.itu_R_709_2))
    }

    @Test func aFileNeverClosedStillOpens() async throws {
        let url = temporary()
        let copy = temporary()
        defer { for file in [url, copy] { try? FileManager.default.removeItem(at: file) } }
        let writer = try MovieWriter(url: url, format: .init(width: 640, height: 360, fps: 30, rotation: 90))
        try await write(writer, frames: 300)
        // What a crash leaves: the bytes on disk now.
        try await Task.sleep(for: .seconds(1))
        try FileManager.default.copyItem(at: url, to: copy)
        let seconds = try await AVURLAsset(url: copy).load(.duration).seconds
        #expect(seconds >= 10 - 2 * MovieWriter.fragmentSeconds, "only \(seconds) s")
        _ = try await writer.finish()
    }

    @Test func nothingRecordedIsAnError() async throws {
        let url = temporary()
        let writer = try MovieWriter(url: url, format: .init(width: 640, height: 360, fps: 30, rotation: 0))
        await #expect(throws: MovieWriterError.empty) { try await writer.finish() }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func nearTheLimitANewFileWithoutLosingAFrame() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cam-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Any byte is past the limit: a new file at every check.
        let recorder = try SegmentedRecorder(limit: 1, checkEvery: 90) { index in
            try MovieWriter(
                url: folder.appendingPathComponent("\(index).mov"),
                format: .init(width: 640, height: 360, fps: 30, rotation: 0))
        }
        let buffer = try frame(SIMD3(0.5, 0.4, 0.3))
        for i in 0..<300 {
            try await waitUntil { recorder.isReady }
            try recorder.append(buffer, at: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        let files = try await recorder.finish().map { try $0.result.get() }
        #expect(files.count >= 2)
        #expect(files.map(\.frames).reduce(0, +) == 300)
        #expect(files.map(\.dropped).reduce(0, +) == 0)
        #expect(Swift.abs(files.map(\.seconds).reduce(0, +) - 10) < 0.001)
    }

    /// The encoder pauses now and then: the frames of a short pause wait for
    /// it, those that still wait at the stop are written, and only a long
    /// pause loses some (the oldest).
    @Test(arguments: [(pause: 5, lost: 0), (pause: 8, lost: 0), (pause: 11, lost: 3)])
    func aPauseOfTheEncoder(pause: Int, lost: Int) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try MovieWriter(url: url, format: .init(width: 640, height: 360, fps: 30, rotation: 0))
        let buffer = try frame(SIMD3(0.5, 0.4, 0.3))
        for i in 0..<20 {
            try await waitUntil { writer.isReady }
            try writer.append(buffer, at: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        writer.paused = true
        for i in 20..<20 + pause { try writer.append(buffer, at: CMTime(value: CMTimeValue(i), timescale: 30)) }
        #expect(writer.dropped == lost)
        writer.paused = false
        let file = try await writer.finish()
        #expect(file.frames == 20 + pause - lost)
        #expect(file.dropped == lost)
        #expect(Swift.abs(file.seconds - Double(20 + pause) / 30) < 0.001)
    }

    /// At the encoder's pace: this is not a speed test.
    private func write(_ writer: MovieWriter, frames: Int) async throws {
        let buffer = try frame(SIMD3(0.5, 0.4, 0.3))
        for i in 0..<frames {
            try await waitUntil { writer.isReady }
            try writer.append(buffer, at: CMTime(value: CMTimeValue(i), timescale: 30))
        }
    }

    private func waitUntil(_ ready: () -> Bool) async throws {
        for _ in 0..<5000 where !ready() { try await Task.sleep(for: .milliseconds(2)) }
        #expect(ready(), "the encoder never got ready")
    }
}
