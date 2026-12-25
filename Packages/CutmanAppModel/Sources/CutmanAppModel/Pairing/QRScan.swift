import CutmanProtocol
import Foundation

/// What the scanner does with a QR it reads: only CutManAI pairing QRs pass.
public enum QRScanOutcome: Sendable, Equatable {
    case invite(PairingInvite)
    /// Not usable: the sentence the scanner shows (it keeps scanning).
    case refused(String)
}

public enum QRScan {
    public static let notCutman = String(localized: "Questo non è un QR di CutManAI")
    public static let otherVersion = String(localized: "Questo QR è di un'altra versione di CutManAI: aggiorna l'app.")
    public static let invalid = String(localized: "QR di CutManAI non valido: in regia fanne comparire uno nuovo.")

    /// Any text a QR can hold (untrusted: anyone can print a QR).
    public static func evaluate(_ payload: String) -> QRScanOutcome {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        // Another app's QR (a web link, Wi-Fi, plain text) says so plainly,
        // whatever the parser would call it.
        guard trimmed.lowercased().hasPrefix("cutman://") else { return .refused(notCutman) }
        do {
            return .invite(try PairingInvite(uri: trimmed))
        } catch {
            switch error {
            case .notACutmanInvite: return .refused(notCutman)
            case .unsupportedVersion: return .refused(otherVersion)
            default: return .refused(invalid)
            }
        }
    }
}

/// The camera reads the same QR many times a second: the same text is
/// handled once per `interval`, a different one at once.
public struct ScanDebouncer: Sendable {
    public let interval: TimeInterval
    private var last: (payload: String, at: Date)?

    public init(interval: TimeInterval = 2) {
        self.interval = interval
    }

    public mutating func shouldHandle(_ payload: String, at now: Date) -> Bool {
        if let last, last.payload == payload, now.timeIntervalSince(last.at) < interval {
            return false
        }
        last = (payload, now)
        return true
    }
}
