import Foundation

/// The file of «Registro errori».
public enum TroubleReport {
    /// - Parameters:
    ///   - header: the app and the phone.
    ///   - folder: the one of the recordings.
    public static func text(header: [String], folder: URL, journal: CameraJournal?) async -> String {
        let lines = await journal?.text() ?? ""
        return await Blocking.run {
            // The words of iOS may have the name of a disk or of a file in them.
            let drive = DriveFailureLog(folder: folder).all.map { failure in
                var plain = failure
                plain.causes = failure.causes.map(\.withoutNames)
                return plain
            }
            return [
                header.joined(separator: "\n"),
                "== Fotocamera, errori ==\n" + json(CameraFailureLog(folder: folder).all),
                "== Supporto esterno, errori ==\n" + json(drive),
                "== Fotocamera, diario ==\n" + (lines.isEmpty ? "vuoto" : lines),
            ].joined(separator: "\n\n") + "\n"
        }
    }

    private static func json<Entry: Codable & Sendable>(_ all: [Entry]) -> String {
        guard !all.isEmpty, let data = try? FailureLog<Entry>.encoder.encode(all) else { return "nessuno" }
        return String(decoding: data, as: UTF8.self)
    }
}
