import CutmanCamera
import SwiftUI
import UIKit

/// One column on a phone held upright, two on one lying down (O19).
struct SettingsColumns<Left: View, Right: View>: View {
    @Environment(\.verticalSizeClass) private var height
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right

    var body: some View {
        ScrollView {
            // The same views in both: a turn keeps what is being typed.
            let layout =
                height == .compact
                ? AnyLayout(HStackLayout(alignment: .top, spacing: 14)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
            layout {
                VStack(alignment: .leading, spacing: 14) { left }.frame(maxWidth: .infinity, alignment: .top)
                VStack(alignment: .leading, spacing: 14) { right }.frame(maxWidth: .infinity, alignment: .top)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Palette.background)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A yellow line: why something is not as asked.
struct SettingsNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Palette.yellow)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// «LUT   Contrasto ›»
struct SettingsLink: View {
    let title: String
    let value: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Text(title).foregroundStyle(Palette.text)
                Spacer(minLength: 12)
                Text(value).fontWeight(.semibold).foregroundStyle(Palette.yellow).lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.muted)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("settings.\(title.lowercased())")
    }
}

/// Two buttons side by side; one over the other when their words are long.
struct ButtonPair<Buttons: View>: View {
    @ViewBuilder let buttons: Buttons

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { buttons }
            VStack(spacing: 10) { buttons }
        }
    }
}

/// The round mark of the one in use.
struct ChoiceMark: View {
    let isOn: Bool

    var body: some View {
        Image(systemName: isOn ? "largecircle.fill.circle" : "circle")
            .font(.title3)
            .foregroundStyle(isOn ? Palette.yellow : Palette.dim)
            .accessibilityHidden(true)
    }
}

/// «···»
struct MoreMenu<Items: View>: View {
    let name: String
    @ViewBuilder let items: Items

    var body: some View {
        Menu {
            items
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(Palette.text)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Altro per \(name)")
        .accessibilityIdentifier("more.\(name)")
    }
}

/// The questions of the pages, over everything (O18c, O18d).
enum PageCard: Identifiable {
    case name(title: String, start: String, detail: String?, action: String, save: @MainActor (String) async -> String?)
    case delete(title: String, text: String, confirm: @MainActor () async -> Void)

    var id: String {
        switch self {
        case .name(let title, let start, _, _, _): "\(title) \(start)"
        case .delete(let title, _, _): title
        }
    }
}

extension View {
    func pageCard(_ card: Binding<PageCard?>, host: CameraHost) -> some View {
        fullScreenCover(item: card) { open in
            PageCardView(host: host, card: open) { card.wrappedValue = nil }
                .presentationBackground(.clear)
        }
        // The dark does not slide in from below.
        .transaction(value: card.wrappedValue?.id) { $0.disablesAnimations = true }
    }
}

extension View {
    /// «Annulla» at the bottom of a page: nothing on it moves.
    func undoBar(_ host: CameraHost, isShown: Bool = true) -> some View {
        overlay(alignment: .bottom) {
            if isShown, let notice = host.undoNotice {
                CameraNoticeView(notice: notice) { Task { await host.undoPreset() } }
                    .frame(maxWidth: 520)
                    .padding(12)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: host.undoNotice)
    }
}

private struct PageCardView: View {
    let host: CameraHost
    let card: PageCard
    let close: () -> Void
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        CardOver(isLandscape: height == .compact, bottomInset: host.place.insets.bottom, identifier: "page.card") {
            switch card {
            case .name(let title, let start, let detail, let action, let save):
                NameCard(title: title, start: start, detail: detail, action: action, save: save, close: close)
            case .delete(let title, let text, let confirm):
                VStack(alignment: .leading, spacing: 14) {
                    CardTitle(text: title)
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("card.reason")
                    CardButtons(action: "Elimina", kind: .destructive, cancelled: close) {
                        close()
                        Task { await confirm() }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// A name to give: refused ones stay here, with the reason.
struct NameCard: View {
    let title: String
    var detail: String?
    let action: String
    let save: @MainActor (String) async -> String?
    let close: () -> Void
    @State private var name: String
    @State private var problem: String?
    @State private var isSaving = false

    init(
        title: String, start: String, detail: String? = nil, action: String,
        save: @escaping @MainActor (String) async -> String?, close: @escaping () -> Void
    ) {
        self.title = title
        self.detail = detail
        self.action = action
        self.save = save
        self.close = close
        _name = State(initialValue: start)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(text: title)
            NameField(name: $name, problem: problem)
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("card.detail")
            }
            CardButtons(action: action, isBusy: isSaving, cancelled: close) {
                isSaving = true
                Task {
                    problem = await save(name)
                    isSaving = false
                    if problem == nil { close() }
                }
            }
        }
    }
}

/// Where iOS sends a file.
struct ShareSheet: UIViewControllerRepresentable {
    let file: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
