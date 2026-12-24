import CutmanCamera
import SwiftUI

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

/// «···»
struct MoreMenu<Items: View>: View {
    let name: String
    /// It has a dark round behind it.
    var isOverPicture = false
    @ViewBuilder let items: Items

    var body: some View {
        Menu {
            items
        } label: {
            PlainIcon(.more)
                .foregroundStyle(Palette.text)
                .frame(width: isOverPicture ? 18 : 22, height: isOverPicture ? 18 : 22)
                .padding(isOverPicture ? 5 : 0)
                .background(isOverPicture ? Palette.glass : .clear, in: Circle())
                .padding(isOverPicture ? 5 : 0)
                .frame(width: 44, height: 44, alignment: isOverPicture ? .topTrailing : .center)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Altro per \(name)")
        .accessibilityIdentifier("more.\(name)")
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
