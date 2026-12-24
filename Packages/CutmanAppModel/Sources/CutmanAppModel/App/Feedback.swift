import Foundation
import Observation

/// The message every action leaves on screen (rule of cutman-ai: never an
/// action without visible feedback): working, done, or refused and why.
@MainActor
@Observable
public final class ToastCenter {
    public enum Kind: Sendable, Hashable {
        case working
        case done
        case refused

        public var role: ColorRole {
            switch self {
            case .working: .sending
            case .done: .delivered
            case .refused: .stopped
            }
        }
    }

    public struct Toast: Sendable, Hashable, Identifiable {
        public let id: UUID
        public let text: String
        public let kind: Kind
    }

    public private(set) var current: Toast?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    /// Announcements still to show (`announce`).
    @ObservationIgnored private var waiting: [String] = []
    /// The announcement on screen, and since when.
    @ObservationIgnored private var announced: (id: UUID, since: ContinuousClock.Instant)?

    public init(current: Toast? = nil) {
        self.current = current
    }

    /// Shows `text`, replacing the message on screen. «Working» stays until
    /// the next message; the others go away by themselves.
    public func show(_ text: String, _ kind: Kind) {
        if let announced, let current, current.id == announced.id,
            ContinuousClock.now - announced.since < .seconds(Self.seconds(current) / 2)
        {
            // Covered before it could be read: shown again after this one.
            waiting.insert(current.text, at: 0)
        }
        announced = nil
        let toast = Toast(id: UUID(), text: text, kind: kind)
        current = toast
        hideTask?.cancel()
        guard kind != .working else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.seconds(toast)))
            guard !Task.isCancelled, self?.current?.id == toast.id else { return }
            self?.current = nil
            self?.showNextAnnouncement()
        }
    }

    /// Something that happened by itself and is said once: it waits for the
    /// message on screen to go, and comes back if another one covers it.
    public func announce(_ text: String) {
        waiting.append(text)
        if current == nil { showNextAnnouncement() }
    }

    private func showNextAnnouncement() {
        guard !waiting.isEmpty else { return }
        show(waiting.removeFirst(), .done)
        announced = current.map { ($0.id, ContinuousClock.now) }
    }

    /// Long enough to read it.
    private static func seconds(_ toast: Toast) -> Double {
        max(toast.kind == .refused ? 6 : 3.5, Double(toast.text.count) / 14)
    }

    public func clear() {
        waiting = []
        announced = nil
        hideTask?.cancel()
        current = nil
    }
}

/// The five tabs (ARCHITETTURA § 8), the camera first.
public enum AppTab: String, CaseIterable, Identifiable, Sendable {
    case camera
    case videos
    case transfers
    case connection
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .camera: "Camera"
        case .videos: "Video"
        case .transfers: "Trasferimenti"
        case .connection: "Connessione"
        case .settings: "Impostazioni"
        }
    }

    /// SF Symbol, close to the N4-N6 icons.
    public var systemImage: String {
        switch self {
        case .camera: "camera"
        case .videos: "video"
        case .transfers: "arrow.up"
        case .connection: "wifi"
        case .settings: "gearshape"
        }
    }

    /// Accessibility identifier of the screen (UI tests). On iOS 26 an
    /// identifier inside `.tabItem` does not reach the tab button, so UI
    /// tests find tabs by their label and screens by this.
    public var screenIdentifier: String { "screen.\(rawValue)" }
}

/// The camera, as the scanner finds it.
public enum CameraState: Sendable, Hashable {
    case checking
    case ready
    /// The videomaker said no: only Settings can change it.
    case denied
    /// No camera (the simulator) or it cannot start.
    case unavailable

    public var message: String? {
        switch self {
        case .checking, .ready: nil
        case .denied:
            "CutManAI non può usare la fotocamera. Per inquadrare il QR, in Impostazioni › CutManAI accendi «Fotocamera»."
        case .unavailable:
            "La fotocamera non è disponibile su questo dispositivo."
        }
    }
}

/// Why the library cannot do what was asked.
public enum LibraryNotice: Sendable, Hashable {
    /// No access at all.
    case denied
    /// Limited access: picking works, «Invio automatico» does not see new recordings.
    case needsFullAccess
    /// Limited access: a picked video is not among those the app may read.
    case outsideSelection

    public var message: String {
        switch self {
        case .denied:
            "CutManAI non può vedere la galleria. In Impostazioni › CutManAI › Foto scegli «Accesso completo»."
        case .outsideSelection:
            "Con l'accesso limitato CutManAI legge solo i video che le hai consentito. In Impostazioni › CutManAI › Foto scegli «Accesso completo», o aggiungi questi video ai consentiti, poi sceglili di nuovo."
        case .needsFullAccess:
            "Per l'invio automatico serve l'accesso completo alla galleria: con l'accesso limitato i video nuovi non si vedono. In Impostazioni › CutManAI › Foto scegli «Accesso completo»."
        }
    }
}
