import CoreGraphics
import Foundation
import Observation

/// The tiles of the LUTs: one still drawing through each of them, at full
/// strength. Made once per LUT, away from the main thread, and kept: the
/// colours under an id never change, «Crea» and «Importa» give a new one. The
/// camera has nothing to do with it.
@MainActor
@Observable
public final class LUTPictures {
    private var images: [String: CGImage] = [:]
    @ObservationIgnored private var making: [String: Task<CGImage?, Never>] = [:]
    @ObservationIgnored private let painter = LUTPainter()
    /// How many were made (tests).
    @ObservationIgnored private(set) var made = 0

    /// - Parameter id: `nil` = «Nessuno», the drawing as it is.
    /// - Returns: 3:2; `nil` until it is ready, or when the LUT cannot be read.
    public func image(for id: String?) -> CGImage? { images[Self.key(id)] }

    func make(_ id: String?, table: @escaping @Sendable (String) -> CubeLUT?) async {
        let key = Self.key(id)
        guard images[key] == nil else { return }
        // The strip and the page may ask together.
        if let same = making[key] {
            _ = await same.value
            return
        }
        let painter = painter
        let work = Task(priority: .utility) { await painter.paint(id, table: table) }
        making[key] = work
        let image = await work.value
        // Deleted meanwhile.
        guard making.removeValue(forKey: key) != nil, let image else { return }
        images[key] = image
        made += 1
    }

    func forget(_ id: String) {
        making[id] = nil
        images[id] = nil
    }

    private static func key(_ id: String?) -> String { id ?? "" }
}

/// One at a time: a table of 65 points is 4 MB.
private actor LUTPainter {
    private lazy var drawing = LUTDrawing.pixels()

    func paint(_ id: String?, table: @Sendable (String) -> CubeLUT?) -> CGImage? {
        guard let id else { return LUTDrawing.image(drawing, through: nil) }
        return table(id).flatMap { LUTDrawing.image(drawing, through: $0) }
    }
}

extension CameraController {
    /// For a tile that is on the screen, whatever the camera does. It returns
    /// when `pictures` has it; the second time at once.
    public func makePicture(of id: String?) async {
        let environment = environment
        await pictures.make(id) { environment.passingTable($0) }
        // The library knows now that the file is damaged.
        if pictures.image(for: id) == nil { readLUTs() }
    }
}
