import CutmanAppModel
import SwiftUI

/// One sheet over the camera: from the bottom of a phone held upright, from
/// the side of the thumb of one lying down, with the camera in sight and dimmed
/// behind it. Not a sheet of iOS: that one has no side, and hides what the
/// camera has to say.
struct SheetPlace<Content: View>: View {
    let layout: CameraLayout
    var wide = false
    let close: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var isStill

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .contentShape(Rectangle())
                .onTapGesture(perform: close)
                .accessibilityHidden(true)
                .transition(.opacity)
            content
                .frame(maxWidth: .infinity, maxHeight: layout.isLandscape ? .infinity : nil)
                .background(Palette.sheet, in: shape)
                .clipShape(shape)
                .place(layout.sheet(wide: wide), alignment: .bottom)
                .transition(isStill ? .opacity : .move(edge: edge))
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape, close)
        }
    }

    private var edge: Edge { !layout.isLandscape ? .bottom : layout.isMirrored ? .leading : .trailing }

    private var shape: UnevenRoundedRectangle {
        switch edge {
        case .bottom: UnevenRoundedRectangle(cornerRadii: .init(topLeading: 28, topTrailing: 28))
        case .leading: UnevenRoundedRectangle(cornerRadii: .init(bottomTrailing: 28, topTrailing: 28))
        default: UnevenRoundedRectangle(cornerRadii: .init(topLeading: 28, bottomLeading: 28))
        }
    }
}

/// Title, ✕ and what scrolls under them. Upright, as tall as what it shows.
struct SheetBody<Content: View, Footer: View>: View {
    let title: String
    let identifier: String
    /// Of the title: which page of the sheet it is.
    var page = ""
    let layout: CameraLayout
    let host: CameraHost
    var back: (() -> Void)?
    let close: () -> Void
    @ViewBuilder let content: Content
    /// Under what scrolls, always in sight.
    @ViewBuilder let footer: Footer
    @State private var height = 0.0

    var body: some View {
        VStack(spacing: 12) {
            SheetHeader(title: title, page: page, back: back, close: close)
            if let notice = host.sheetNotice {
                CameraNoticeView(notice: notice) {}
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: layout.isLandscape ? .infinity : height)
            footer
        }
        .padding(.top, layout.isLandscape ? 10 : 14)
        .padding(.horizontal, 18)
        // The rounded corner of a phone lying down.
        .padding(layout.isMirrored ? .leading : .trailing, layout.isLandscape ? 8 : 0)
        .padding(.bottom, max(layout.isLandscape ? 12 : 18, host.place.insets.bottom - 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

extension SheetBody where Footer == EmptyView {
    init(
        title: String, identifier: String, page: String = "", layout: CameraLayout, host: CameraHost,
        back: (() -> Void)? = nil, close: @escaping () -> Void, @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title, identifier: identifier, page: page, layout: layout, host: host, back: back, close: close, content: content,
            footer: { EmptyView() })
    }
}

struct SheetHeader: View {
    let title: String
    var page = ""
    var back: (() -> Void)?
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let back {
                RoundButton(name: "Indietro", side: 44, action: back) { PlainIcon(.back).frame(width: 20, height: 20) }
                    .accessibilityIdentifier("sheet.back")
            }
            Text(title)
                .font(.title2.weight(.semibold))
                .fontWidth(.condensed)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(page)
            Spacer(minLength: 0)
            RoundButton(name: "Chiudi", side: 44, action: close) { PlainIcon(.close).frame(width: 20, height: 20) }
                .accessibilityIdentifier("sheet.close")
        }
        .frame(minHeight: 44)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// A round button of the shell with an icon of ours.
struct RoundButton<Icon: View>: View {
    let name: String
    var side = 50.0
    let action: () -> Void
    @ViewBuilder let icon: Icon

    var body: some View {
        Button(action: action) {
            icon
                .foregroundStyle(Palette.text)
                .frame(width: side, height: side)
                .background(Palette.card, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}
