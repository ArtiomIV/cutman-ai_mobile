import CoreVideo
import Foundation

/// The way of a frame: LUT, file, screen, in this order. The file is served
/// first and gets what the LUT made, or the original; what the screen adds is
/// drawn afterwards, on a copy.
///
/// Confined to the frames' queue, `setLUT` and `setPreview` excluded.
final class FrameRouter: @unchecked Sendable {
    // @unchecked: `lutInVideo` belongs to the frames' queue; the two renderers
    // guard what is set from outside.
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

    init() throws {
        lut = try LUTRenderer()
        composer = try? PreviewComposer()
    }

    func setPreview(_ setup: PreviewSetup) { try? composer?.set(setup) }

    /// - Parameters:
    ///   - write: the frame for the file, at once.
    ///   - deliver: a picture for the screen, later and on another queue.
    func route(
        _ original: CVPixelBuffer, isRecording: Bool, write: (CVPixelBuffer) -> Void,
        deliver: @escaping @Sendable (Unchecked<CVPixelBuffer>) -> Void
    ) -> Result {
        let started = DispatchTime.now().uptimeNanoseconds
        var shown = original
        var failed = false
        do {
            shown = try lut.render(original)
        } catch {
            // The original goes on: a video without the LUT is better than none.
            failed = true
        }
        let spent = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
        write(lutInVideo ? shown : original)
        let outcome =
            composer?.submit(original: original, shown: shown, isRecording: isRecording, deliver: deliver) ?? .plain
        return Result(screen: outcome == .plain ? shown : nil, renderSeconds: spent, renderFailed: failed)
    }
}
