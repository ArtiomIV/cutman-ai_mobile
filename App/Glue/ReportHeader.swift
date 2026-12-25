import UIKit

/// The first lines of «Registro errori». The file is for who looks for the
/// error, not for the operator: it has one language.
@MainActor
enum ReportHeader {
    static var lines: [String] {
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
