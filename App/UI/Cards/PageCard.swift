import CutmanCamera
import SwiftUI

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
                    CardButtons(action: String(localized: "Elimina"), kind: .destructive, cancelled: close) {
                        close()
                        Task { await confirm() }
                    }
                }
            }
        }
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
