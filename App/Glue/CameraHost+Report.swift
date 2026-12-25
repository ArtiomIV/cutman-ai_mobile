import CutmanCamera
import UIKit

/// «Registro errori»: a file the operator sends himself, if he wants.
extension CameraHost {
    /// - Returns: `nil` when it could not be written; it is said.
    func makeReport() async -> URL? {
        guard let folder = parts.store?.root else {
            answer(CameraNotice(
                tone: .bad, title: String(localized: "Registro non creato"),
                detail: String(localized: "Libera spazio sul telefono.")))
            return nil
        }
        let text = await TroubleReport.text(header: ReportHeader.lines, folder: folder, journal: parts.journal)
        let day = Date().formatted(.iso8601.year().month().day())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("CutManAI-registro-\(day).txt")
        do {
            try Data(text.utf8).write(to: file, options: .atomic)
            return file
        } catch {
            answer(CameraNotice(
                tone: .bad, title: String(localized: "Registro non creato"),
                detail: String(localized: "Libera spazio sul telefono.")))
            return nil
        }
    }
}
