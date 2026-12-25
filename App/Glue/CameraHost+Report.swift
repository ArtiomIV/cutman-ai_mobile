import CutmanCamera
import UIKit

/// «Registro errori»: a file the operator sends himself, if he wants.
extension CameraHost {
    /// - Returns: `nil` when it could not be written; it is said.
    func makeReport() async -> URL? {
        guard let folder = parts.store?.root else {
            answer(CameraNotice(tone: .bad, title: "Registro non creato", detail: "Libera spazio sul telefono."))
            return nil
        }
        let text = await TroubleReport.text(header: Self.reportHeader, folder: folder, journal: parts.journal)
        let day = Date().formatted(.iso8601.year().month().day())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("CutManAI-registro-\(day).txt")
        do {
            try Data(text.utf8).write(to: file, options: .atomic)
            return file
        } catch {
            answer(CameraNotice(tone: .bad, title: "Registro non creato", detail: "Libera spazio sul telefono."))
            return nil
        }
    }

    private static var reportHeader: [String] {
        let info = Bundle.main.infoDictionary
        // The build knows its commit only when it is told (`CutmanCommit`).
        let commit = info?["CutmanCommit"] as? String
        let made = (try? Bundle.main.executableURL?.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        return [
            "CutManAI \(LiveComposition.appVersion)",
            "Commit: \(commit.flatMap { $0.isEmpty ? nil : $0 } ?? "non indicato")",
            "Compilata: \(made?.ISO8601Format() ?? "?")",
            "Telefono: \(model)",
            "iOS \(UIDevice.current.systemVersion)",
            "Creato: \(Date().ISO8601Format())",
        ]
    }

    /// «iPhone17,2»: the kind, not the name its owner gave it.
    private static var model: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
