import CutmanCamera
import SwiftUI
import UIKit

/// A card in front of the camera or of a page (O17, O18): at the bottom of a
/// phone held upright, in the middle of one lying down. It makes room for the
/// keyboard.
struct CardOver<Content: View>: View {
    let isLandscape: Bool
    /// Of the screen, under the buttons of a phone held upright.
    let bottomInset: Double
    var identifier = "card"
    @ViewBuilder let content: Content
    @State private var height = 0.0
    @State private var field: CGRect?

    var body: some View {
        GeometryReader { proxy in
            KeyboardReader { keyboard in
                let top = isLandscape ? max(0, (proxy.size.height - height) / 2) : max(0, proxy.size.height - height)
                ZStack(alignment: isLandscape ? .center : .bottom) {
                    Color.black.opacity(0.65).accessibilityHidden(true)
                    card(most: proxy.size.height)
                        .offset(y: -dodge(keyboard, top: top, in: proxy.size.height))
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .ignoresSafeArea()
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func card(most: Double) -> some View {
        ScrollView {
            content
                .environment(\.cardField, $field)
                .fixedSize(horizontal: false, vertical: true)
                .padding(20)
                .padding(.bottom, isLandscape ? 0 : bottomInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .coordinateSpace(name: "card")
                .onGeometryChange(for: Double.self) { $0.size.height } action: { height = min($0, most - 24) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: isLandscape ? 480 : .infinity, maxHeight: height == 0 ? nil : height)
        .background(Palette.card, in: shape)
        .overlay(shape.strokeBorder(Palette.border))
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(.isModal)
    }

    private var shape: UnevenRoundedRectangle {
        isLandscape
            ? UnevenRoundedRectangle(cornerRadii: .init(topLeading: 16, bottomLeading: 16, bottomTrailing: 16, topTrailing: 16))
            : UnevenRoundedRectangle(cornerRadii: .init(topLeading: 24, topTrailing: 24))
    }

    /// The whole card over the keyboard if it fits, at least the field if not.
    private func dodge(_ keyboard: Double, top: Double, in screen: Double) -> Double {
        KeyboardDodge.offset(
            top: top, height: height, field: field.map { $0.maxY }, keyboard: keyboard, screen: screen)
    }
}

/// How far up something goes so that the keyboard does not hide it.
enum KeyboardDodge {
    static func offset(top: Double, height: Double, field: Double?, keyboard: Double, screen: Double) -> Double {
        guard keyboard > 0 else { return 0 }
        let free = screen - keyboard
        let whole = top + height - free
        guard whole > 0 else { return 0 }
        // 44: the status bar, or the island of a phone lying down.
        if top - whole >= 44 { return whole }
        guard let field else { return min(whole, max(0, top)) }
        return max(0, top + field + 12 - free)
    }
}

/// The height of the keyboard: these screens go under it on purpose.
struct KeyboardReader<Content: View>: View {
    @ViewBuilder let content: (Double) -> Content
    @State private var height = 0.0

    var body: some View {
        content(height)
            .animation(.easeOut(duration: 0.25), value: height)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                let screen = (note.object as? UIScreen)?.bounds.height ?? end.maxY
                height = max(0, screen - end.minY)
            }
    }
}

extension EnvironmentValues {
    /// Where the text field is in its card.
    @Entry var cardField: Binding<CGRect?> = .constant(nil)
}

/// The name of a LUT or of a preset, with the reason it was refused under it.
struct NameField: View {
    @Binding var name: String
    let problem: String?
    @Environment(\.cardField) private var place
    @FocusState private var isWriting: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text("Nome").font(.subheadline).foregroundStyle(Palette.text).accessibilityHidden(true)
                TextField("Nome", text: $name)
                    .focused($isWriting)
                    .submitLabel(.done)
                    .onSubmit { isWriting = false }
                    .autocorrectionDisabled()
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 46)
                    .background(Palette.background, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(problem != nil ? Palette.red : isWriting ? Palette.yellow : Palette.strongBorder))
                    .accessibilityIdentifier("card.name")
            }
            // Its line is always there: the buttons do not move.
            Text(problem ?? " ")
                .font(.footnote)
                .foregroundStyle(Palette.red)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(problem == nil)
                .accessibilityIdentifier("card.problem")
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("card")) } action: { place.wrappedValue = $0 }
        .onChange(of: problem) { _, new in
            if let new { UIAccessibility.post(notification: .announcement, argument: new) }
        }
    }
}

struct CardTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.title3.weight(.semibold))
            .foregroundStyle(Palette.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// «Annulla» and what is about to be done.
struct CardButtons: View {
    var cancel = "Annulla"
    let action: String
    var kind = CutmanButtonStyle.Kind.primary
    var isBusy = false
    let cancelled: () -> Void
    let done: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(cancel, action: cancelled)
                .buttonStyle(.ghost)
                .disabled(isBusy)
                .accessibilityIdentifier("card.cancel")
            Button(action: done) {
                if isBusy { ProgressView().tint(Palette.background) } else { Text(action) }
            }
            .buttonStyle(CutmanButtonStyle(kind: kind))
            .disabled(isBusy)
            .accessibilityLabel(isBusy ? "Salvo" : action)
            .accessibilityIdentifier("card.done")
        }
    }
}

/// The cards of the camera. The picture goes into `slot`, where a card has
/// room for it: there is one, live.
struct CameraCardView: View {
    let host: CameraHost
    let card: CameraHost.Card
    let layout: CameraLayout
    @Binding var slot: PicturePlace

    var body: some View {
        switch card {
        case .reading(let file):
            CardOver(isLandscape: layout.isLandscape, bottomInset: host.place.insets.bottom, identifier: "camera.card") {
                VStack(alignment: .leading, spacing: 14) {
                    CardTitle(text: "Leggo il LUT")
                    HStack(spacing: 12) {
                        ProgressView().tint(Palette.yellow)
                        Text("«\(file.name)»").font(.subheadline).foregroundStyle(Palette.muted).lineLimit(2)
                    }
                    Button("Annulla") { host.dismissCard() }.buttonStyle(.ghost)
                }
            }
        case .importing(let draft): ImportCard(host: host, draft: draft, layout: layout, slot: $slot)
        case .creating(let draft):
            if let controller = host.controller {
                CreateLUTView(host: host, controller: controller, draft: draft, layout: layout, slot: $slot)
            }
        case .newPreset:
            CardOver(isLandscape: layout.isLandscape, bottomInset: host.place.insets.bottom, identifier: "camera.card") {
                if let controller = host.controller {
                    NameCard(
                        title: "Nuovo preset", start: controller.book.proposedName,
                        detail: controller.book.current.longSummary(lutName: controller.lutName), action: "Salva"
                    ) {
                        await host.createPreset(named: $0)
                    } close: {
                        host.dismissCard()
                    }
                }
            }
        case .refused(let reason):
            CardOver(isLandscape: layout.isLandscape, bottomInset: host.place.insets.bottom, identifier: "camera.card") {
                VStack(alignment: .leading, spacing: 14) {
                    CardTitle(text: "Questo file non si può importare")
                    Text(reason)
                        .font(.subheadline)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("card.reason")
                    CardButtons(cancel: "Chiudi", action: "Scegli un altro file") {
                        host.dismissCard()
                    } done: {
                        host.dismissCard()
                        host.pickLUT()
                    }
                }
            }
        }
    }
}

/// O17a.
private struct ImportCard: View {
    let host: CameraHost
    @Bindable var draft: LUTImport
    let layout: CameraLayout
    @Binding var slot: PicturePlace

    var body: some View {
        CardOver(isLandscape: layout.isLandscape, bottomInset: host.place.insets.bottom, identifier: "camera.card") {
            VStack(alignment: .leading, spacing: 14) {
                CardTitle(text: "Importa LUT")
                PictureSlot(place: $slot, state: host.controller?.state).frame(height: layout.isLandscape ? 116 : 150)
                VStack(alignment: .leading, spacing: 6) {
                    NameField(name: $draft.name, problem: draft.problem)
                    CardButtons(action: "Importa e usa", isBusy: draft.isSaving) {
                        host.dismissCard()
                    } done: {
                        Task { await host.saveImport() }
                    }
                }
            }
        }
    }
}

/// The place of the live picture, which is moved here over the card
/// (`CameraScreen`). Until it comes, or if it never does, this says so: never
/// a black box.
///
/// While a card turns there are two of them: see `PicturePlace`.
struct PictureSlot: View {
    @Binding var place: PicturePlace
    let state: RecordingState?
    @State private var id = UUID()

    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(Color.black)
            .overlay {
                if case .unavailable = state {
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

    nonisolated static let space = "camera"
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
