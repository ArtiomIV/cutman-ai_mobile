import CoreGraphics
import Foundation
import Observation

/// The live picture through every LUT, about once a second while asked. Apart
/// from the controller: only the strip redraws.
@MainActor
@Observable
public final class LUTThumbnails {
    private var images: [String: CGImage] = [:]
    private var plain: CGImage?

    /// - Parameter id: `nil` = «Nessuno».
    /// - Returns: upright, 16:9 or 9:16 as the phone is held; `nil` until the
    ///   first one is ready.
    public func image(for id: String?) -> CGImage? {
        guard let id else { return plain }
        return images[id]
    }

    func set(_ made: Thumbnails) {
        plain = made.plain
        images = made.images
    }

    func clear() {
        plain = nil
        images = [:]
    }
}

struct Thumbnails: Sendable {
    var plain: CGImage?
    var images: [String: CGImage]
}

extension CameraController {
    /// While the strip or the list of the LUTs is on the screen. Off, nothing
    /// is computed; the last ones stay until the camera closes. It goes on by
    /// itself when the camera opens again.
    public func showThumbnails(_ on: Bool) {
        wantsThumbnails = on
        followThumbnails()
    }

    /// Why the thumbnails stand still, or `nil`. The last ones stay.
    public var thumbnailsOffText: String? {
        guard isSplitOffForRate, let active else { return nil }
        return String(localized: "Mentre registri a \(String(active.fps)) fps le anteprime restano ferme.")
    }

    func followThumbnails() {
        let wanted = wantsThumbnails && state != .off
        guard wanted != (drawingThumbnails != nil) else { return }
        drawingThumbnails?.cancel()
        drawingThumbnails = nil
        guard wanted else { return }
        drawingThumbnails = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                await self?.drawThumbnails()
                // A hot phone has better things to do.
                let pause = self?.heat == .normal ? 1 : 5
                try? await Task.sleep(for: .seconds(pause))
            }
        }
    }

    private func drawThumbnails() async {
        // A fast recording needs the whole phone.
        guard state != .off, !isSplitOffForRate, let frame = await driver.smallFrame(rotation: previewRotation)
        else { return }
        let ids = luts.filter { !$0.isDamaged }.map(\.id)
        let environment = environment
        let made = await Task.detached(priority: .utility) {
            var images: [String: CGImage] = [:]
            for id in ids where !Task.isCancelled {
                if let table = environment.smallTable(id) { images[id] = frame.image(with: table) }
            }
            return Thumbnails(plain: frame.image(with: nil), images: images)
        }.value
        guard !Task.isCancelled, state != .off else { return }
        thumbnails.set(made)
        readLUTs()
    }
}
