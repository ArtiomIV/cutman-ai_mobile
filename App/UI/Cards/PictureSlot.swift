import CutmanCamera
import SwiftUI

/// The place of the live picture, which is moved here over the card
/// (`CameraScreen`). Until it comes, or if it never does, this says so: never
/// a black box.
///
/// While a card turns there are two of them: see `PicturePlace`.
struct PictureSlot: View {
    @Binding var place: PicturePlace
    let state: RecordingState?
    /// The camera is seen through it, where it already is: nothing moves.
    var isWindow = false
    @State private var id = UUID()

    var body: some View {
        RoundedRectangle(cornerRadius: isWindow ? 0 : 12)
            .fill(isWindow ? Color.clear : Color.black)
            .contentShape(Rectangle())
            .overlay {
                if isWindow {
                    EmptyView()
                } else if case .unavailable = state {
                    Text("La fotocamera non si è accesa. Tocca «Annulla», poi «Riprova».")
                        .font(.subheadline)
                        .foregroundStyle(Palette.text)
                        .multilineTextAlignment(.center)
                        .padding(12)
                } else {
                    CameraOpening()
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { place.rects[id] = $0 }
            .onAppear { place.owner = id }
            .accessibilityElement()
            .accessibilityIdentifier("camera.slot")
    }

    nonisolated static let space = "camera"  // not translated: an identifier
}

/// Where the card on screen wants the picture: the place of the last slot that
/// appeared. The one it takes the place of (a turn, a change of tab) goes on
/// speaking after it: it says a new place while it leaves, and that it is gone
/// last of all. Listened to, it left the picture behind the card, black.
///
/// Nothing is forgotten when a slot goes: back from another screen it does not
/// say its place again.
struct PicturePlace: Equatable {
    var owner: UUID?
    var rects: [UUID: CGRect] = [:]

    var rect: CGRect? {
        guard let owner, let rect = rects[owner], !rect.isEmpty else { return nil }
        return rect
    }
}

struct CameraOpening: View {
    var body: some View {
        ProgressView("Accendo la fotocamera…").tint(Palette.yellow).foregroundStyle(Palette.muted)
    }
}
