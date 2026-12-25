import CoreVideo
import Foundation

/// The way of a frame: LUT, file, screen, in this order. The file is served
/// first and gets what the LUT made, or the original; what the screen adds is
/// drawn afterwards, on a copy.
///
/// `route` and `lutInVideo` belong to the frames' queue; the rest is for any.
final class FrameRouter: @unchecked Sendable {
    // @unchecked: `lutInVideo` belongs to the frames' queue; the two renderers
    // guard what is set from outside; `small` is touched only under `lock`.
    struct Result {
        /// To show now; `nil` = it will be delivered, or this one is skipped.
        var screen: CVPixelBuffer?
        var renderSeconds: Double
        /// The LUT failed: the frame went on without it.
        var renderFailed: Bool
        /// The left half is live: see `PreviewSetup.Split.frozen`.
        var isSimulated = false
    }

    let lut: LUTRenderer
    /// `LUTRenderer.render`; tests make it fail.
    private let render: (_ frame: CVPixelBuffer, _ withLUT: Bool) throws -> CVPixelBuffer
    /// `nil` = no comparisons nor aids on this phone; the camera works.
    let composer: PreviewComposer?
    /// «LUT nel video».
    var lutInVideo = true
    private let lock = NSLock()
    /// Who waits for the next frame, small.
    private var small: [(rotation: Int, reply: Reply<SmallFrame?>)] = []

    init(render: ((_ frame: CVPixelBuffer, _ withLUT: Bool) throws -> CVPixelBuffer)? = nil) throws {
        let lut = try LUTRenderer()
        self.lut = lut
        self.render = render ?? { try lut.render($0, withLUT: $1) }
        composer = try? PreviewComposer()
    }

    func setPreview(_ setup: PreviewSetup) { try? composer?.set(setup) }

    /// Of the next frame; `nil` when none comes in time.
    func smallFrame(rotation: Int, timeout: Double = 0.5) async -> SmallFrame? {
        await withCheckedContinuation { continuation in
            let reply = Reply<SmallFrame?>(continuation)
            lock.withLock { small.append((rotation, reply)) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.lock.withLock { self?.small.removeAll { $0.reply === reply } }
                reply.send(nil)
            }
        }
    }

    /// - Parameters:
    ///   - light: for the left half of `.frozen`; `nil` = not known yet.
    ///   - write: the Rec.709 frame for the file, at once; `nil` = a Log that
    ///     could not be converted.
    ///   - deliver: a picture for the screen, later and on another queue.
    func route(
        _ frame: CVPixelBuffer, isRecording: Bool, light: LightChange? = nil, write: (CVPixelBuffer?) -> Void,
        deliver: @escaping @Sendable (Unchecked<CVPixelBuffer>) -> Void
    ) -> Result {
        let started = DispatchTime.now().uptimeNanoseconds
        let asked = lock.withLock {
            defer { small = [] }
            return small
        }
        // A second pass only for who needs the picture without the LUT.
        let needsPlain = lut.hasLUT && (!lutInVideo || !asked.isEmpty || composer?.isPlain == false)
        guard let (original, shown, failed) = pictures(frame, needsPlain: needsPlain) else {
            write(nil)
            asked.forEach { $0.reply.send(nil) }
            return Result(screen: nil, renderSeconds: 0, renderFailed: true)
        }
        let spent = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
        write(lutInVideo ? shown : original)
        for request in asked { request.reply.send(SmallFrame(original, rotation: request.rotation)) }
        let before = light.map {
            // Without the LUT on the right, neither on the left.
            PreviewComposer.Before(change: $0, source: frame, lut: failed ? nil : lut.current)
        }
        let outcome =
            composer?.submit(
                original: original, shown: shown, isRecording: isRecording, before: before, deliver: deliver) ?? .plain
        return Result(
            screen: outcome == .plain ? shown : nil, renderSeconds: spent, renderFailed: failed,
            isSimulated: composer?.isSimulating ?? false)
    }

    /// The frame in Rec.709 without and with the LUT: the other one is better
    /// than none. `nil` = a Log that cannot be converted: nobody could
    /// look at it.
    private func pictures(
        _ frame: CVPixelBuffer, needsPlain: Bool
    ) -> (original: CVPixelBuffer, shown: CVPixelBuffer, failed: Bool)? {
        let isLog = LUTRenderer.isLog(frame)
        let shown = try? render(frame, true)
        if !isLog { return (frame, shown ?? frame, shown == nil) }
        if let shown, !needsPlain { return (shown, shown, false) }
        guard let plain = try? render(frame, false) else { return shown.map { ($0, $0, true) } }
        return (plain, shown ?? plain, shown == nil)
    }
}
