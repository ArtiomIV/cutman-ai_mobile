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
    }

    let lut: LUTRenderer
    /// `nil` = no comparisons nor aids on this phone; the camera works.
    let composer: PreviewComposer?
    /// «LUT nel video».
    var lutInVideo = true
    private let lock = NSLock()
    /// Who waits for the next frame, small.
    private var small: [(rotation: Int, reply: Reply<SmallFrame?>)] = []

    init() throws {
        lut = try LUTRenderer()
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
    ///   - write: the Rec.709 frame for the file, at once; `nil` = a Log that
    ///     could not be converted.
    ///   - deliver: a picture for the screen, later and on another queue.
    func route(
        _ original: CVPixelBuffer, isRecording: Bool, write: (CVPixelBuffer?) -> Void,
        deliver: @escaping @Sendable (Unchecked<CVPixelBuffer>) -> Void
    ) -> Result {
        let started = DispatchTime.now().uptimeNanoseconds
        var shown = original
        var failed = false
        let asked = lock.withLock {
            defer { small = [] }
            return small
        }
        var original = original
        do {
            shown = try lut.render(original)
            if LUTRenderer.isLog(original) {
                // A second pass only for who needs the picture without the LUT.
                let needsPlain = lut.hasLUT && (!lutInVideo || !asked.isEmpty || composer?.isPlain == false)
                original = needsPlain ? try lut.render(original, withLUT: false) : shown
            }
        } catch {
            failed = true
            // The original goes on: a video without the LUT is better than
            // none. Not a Log: nobody could look at it.
            if LUTRenderer.isLog(original) {
                write(nil)
                asked.forEach { $0.reply.send(nil) }
                return Result(screen: nil, renderSeconds: 0, renderFailed: true)
            }
        }
        let spent = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
        write(lutInVideo ? shown : original)
        for request in asked { request.reply.send(SmallFrame(original, rotation: request.rotation)) }
        let outcome =
            composer?.submit(original: original, shown: shown, isRecording: isRecording, deliver: deliver) ?? .plain
        return Result(screen: outcome == .plain ? shown : nil, renderSeconds: spent, renderFailed: failed)
    }
}
