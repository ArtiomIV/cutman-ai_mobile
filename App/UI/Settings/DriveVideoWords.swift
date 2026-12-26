import CutmanAppModel
import CutmanCamera
import Foundation

/// What «Video sul supporto» says.
enum DriveVideoWords {
    /// «Oggi, 21:14», «Ieri, 21:14», «24 dic, 21:14».
    static func when(
        _ date: Date, now: Date = Date(), timeZone: TimeZone = .current, in language: ScreenLanguage = .current,
        locale: Locale = .current
    ) -> String {
        let time = ScreenFormat.time(date, timeZone: timeZone, in: language, locale: locale)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Oggi, \(time)") }
        if let day = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: day) {
            return String(localized: "Ieri, \(time)")
        }
        // not translated: the name of a locale
        var style = Date.FormatStyle(locale: language == .italian ? Locale(identifier: "it_IT") : locale)
        style.timeZone = timeZone
        return "\(date.formatted(style.day().month(.abbreviated))), \(time)"
    }

    /// «3:12», «1:02:05»
    static func length(_ seconds: Double) -> String {
        let whole = Int(max(0, seconds).rounded())
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        let (hours, minutes, rest) = (whole / 3600, whole / 60 % 60, two(whole % 60))
        return hours == 0 ? "\(minutes):\(rest)" : "\(hours):\(two(minutes)):\(rest)"
    }

    /// Under the picture: what it is and its weight, or why it is not to be
    /// touched.
    static func line(_ video: DriveVideo) -> String {
        switch video.state {
        case .ready: weight(video)
        case .unplayable: String(localized: "Non si legge") + " · " + weight(video)
        case .inUse(.writing): String(localized: "Ancora in scrittura")
        case .inUse(.makingStandard): String(localized: "Preparo lo Standard")
        case .inUse(.checking): String(localized: "Controllo il file…")
        case .gone: String(localized: "Non c'è più")
        case .changed: String(localized: "File cambiato")
        }
    }

    /// «HEVC HDR · 2 GB»; for the player «HEVC HDR 60 Mb/s · 2 GB».
    static func weight(_ video: DriveVideo, isFull: Bool = false) -> String {
        let name = isFull ? video.format.fullName : video.format.name
        return [name, video.bytes.map { ScreenFormat.bytes($0) }].compactMap(\.self).joined(separator: " · ")
    }

    /// Why one was not opened, or not deleted.
    static func why(_ refusal: DriveRefusal) -> String {
        switch refusal {
        case .recording: String(localized: "Stai registrando: il supporto serve alla ripresa.")
        case .inUse(.writing): String(localized: "L'app lo sta ancora scrivendo: riprova tra poco.")
        case .inUse(.makingStandard): String(localized: "L'app ne sta facendo lo Standard per la regia: riprova tra poco.")
        case .inUse(.checking): String(localized: "L'app sta controllando questo file: riprova tra poco.")
        case .gone: String(localized: "Sul supporto non c'è più.")
        case .changed: String(localized: "Il file non è più quello registrato: l'app non lo tocca.")
        case .disconnected: String(localized: "Il supporto non è collegato.")
        case .notAllowed: String(localized: "Il supporto non lascia eliminare i file.")
        case .failed: String(localized: "Il supporto ha dato un errore.")
        }
    }

    static var unplayable: String { String(localized: "Questo video non si legge: con «Seleziona» lo puoi eliminare.") }

    // MARK: - The header

    /// «8 video · 56 GB · 900 GB liberi»
    static func summary(count: Int, bytes: Int64, free: Int64?) -> String {
        [
            String(localized: "\(count) video"), count == 0 ? nil : ScreenFormat.bytes(bytes),
            free.map { String(localized: "\(ScreenFormat.bytes($0)) liberi") },
        ].compactMap(\.self).joined(separator: " · ")
    }

    // MARK: - Deleting

    static func deleteButton(count: Int, bytes: Int64) -> String {
        String(localized: "Elimina \(count) video") + " · " + ScreenFormat.bytes(bytes)
    }

    static func askTitle(count: Int) -> String { String(localized: "Eliminare \(count) video?") }

    /// Before everything else: nothing else will be left of them. `nil` = there
    /// is a copy of each.
    static func onlyCopy(_ copies: DriveCopies, of count: Int) -> String? {
        switch copies.nowhere {
        case 0: nil
        case count where count == 1:
            String(localized: "Per l'app è l'unica copia: non è in regia, né sul telefono, né in galleria.")
        case count: String(localized: "Per l'app sono le uniche copie: non sono in regia, né sul telefono, né in galleria.")
        default: someOnly(count: copies.nowhere)
        }
    }

    private static func someOnly(count: Int) -> String {
        String(localized: "\(count) di questi video, per l'app, non hanno altre copie: né in regia, né sul telefono, né in galleria.")
    }

    /// Nothing is said of a regia that has none of them.
    static func askText(_ videos: [DriveVideo], _ copies: DriveCopies) -> String {
        let bytes = ScreenFormat.bytes(videos.reduce(0) { $0 + ($1.bytes ?? 0) })
        var lines = [
            String(localized: "Si liberano \(bytes)."),
            videos.count == 1
                ? String(localized: "Dal supporto sparisce subito e non si recupera.")
                : String(localized: "Dal supporto spariscono subito e non si recuperano."),
        ]
        if copies.inRegia > 0 { lines.append(String(localized: "Quello che ha la regia resta.")) }
        if copies.toSend > 0 { lines.append(toSend(count: copies.toSend)) }
        return lines.joined(separator: " ")
    }

    private static func toSend(count: Int) -> String {
        String(localized: "\(count) video sono ancora da inviare alla regia: il loro Standard è sul telefono, non si tocca.")
    }

    static func working(_ progress: (done: Int, of: Int)?) -> String {
        guard let progress, progress.of > 1 else { return String(localized: "Elimino…") }
        return String(localized: "Elimino \(String(min(progress.done + 1, progress.of))) di \(String(progress.of))…")
    }

    static func deleted(_ result: DriveDeletion) -> CameraNotice {
        CameraNotice(
            tone: .good, title: deleted(count: result.deleted.count),
            detail: String(localized: "Liberati \(ScreenFormat.bytes(result.freedBytes))."))
    }

    static func deleted(count: Int) -> String { String(localized: "\(count) video eliminati dal supporto") }

    static func keptTitle(_ result: DriveDeletion) -> String {
        result.deleted.isEmpty
            ? String(localized: "Non ho eliminato niente")
            : String(localized: "Eliminati \(String(result.deleted.count)) di \(String(result.deleted.count + result.kept.count))")
    }

    // MARK: - Only the row is left

    static func forgetTitle(_ video: DriveVideo) -> String {
        video.state == .gone ? String(localized: "Il file non c'è più") : String(localized: "Il file è cambiato")
    }

    static func forgetText(_ video: DriveVideo) -> String {
        video.state == .gone
            ? String(localized: "\(video.fileName) non è più su \(video.driveName): di solito è stato eliminato o spostato da un computer.")
            : String(localized: "\(video.fileName) su \(video.driveName) non è più quello registrato dall'app: non lo apre e non lo elimina.")
    }

    static var forgotten: CameraNotice {
        CameraNotice(tone: .good, title: String(localized: "Tolto dall'elenco"), detail: String(localized: "Sul supporto non è cambiato niente."))
    }
}
