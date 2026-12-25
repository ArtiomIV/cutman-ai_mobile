import SwiftUI

struct CameraNoticeView: View {
    let notice: CameraNotice
    let undo: () -> Void

    private var color: Color {
        switch notice.tone {
        case .good: Palette.green
        case .warning: Palette.yellow
        case .hot: Palette.orange
        case .bad: Palette.red
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Circle().fill(color).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.text)
                    if let detail = notice.detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(Palette.muted)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("camera.notice")
            if notice.action == .undo {
                button(String(localized: "undo", defaultValue: "Annulla"), undo).accessibilityIdentifier("camera.undo")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, notice.action != nil ? 6 : 10)
        .background(Palette.card.opacity(0.95), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(color))
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .overlay(Capsule().strokeBorder(Palette.strongBorder))
            .contentShape(Capsule())
    }
}
