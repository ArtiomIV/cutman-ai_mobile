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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.sheet, in: shape)
                .clipShape(shape)
                .place(layout.sheet(wide: wide))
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

/// Title, ✕ and what scrolls under them. As tall as the sheet, whatever it
/// shows: a new page slides in under the title, and nothing else moves.
struct SheetBody<Content: View, Footer: View>: View {
    let title: String
    let identifier: String
    /// Of the title: which page of the sheet it is.
    var page = ""
    /// The way the page of now came.
    var slide = PageSlide.forward
    /// What gives the page its rows: a new value moves them gently.
    var rows = AnyHashable(0)
    let layout: CameraLayout
    let host: CameraHost
    var back: (() -> Void)?
    /// «Ripristina»; `nil` = not on this page.
    var restore: (() -> Void)?
    let close: () -> Void
    @ViewBuilder let content: Content
    /// Under what scrolls, always in sight.
    @ViewBuilder let footer: Footer
    @Environment(\.accessibilityReduceMotion) private var isStill

    var body: some View {
        VStack(spacing: SheetSize.gap) {
            SheetHeader(title: title, page: page, back: back, restore: restore, close: close)
            if let notice = host.lastingNotice {
                CameraNoticeView(notice: notice) {}.transition(.opacity)
            }
            ZStack {
                FadingScroll {
                    VStack(alignment: .leading, spacing: SheetSize.gap) { content }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, SheetSize.side)
                // Another page: it starts at the top.
                .id(page)
                .transition(slide.transition(isStill: isStill))
            }
            .frame(maxHeight: .infinity)
            // Not over the list beside it.
            .clipped()
            .padding(.horizontal, -SheetSize.side)
            footer
        }
        .padding(.top, SheetSize.top(layout))
        .padding(.horizontal, SheetSize.side)
        // The rounded corner of a phone lying down.
        .padding(layout.isMirrored ? .leading : .trailing, layout.isLandscape ? 8 : 0)
        .padding(.bottom, SheetSize.bottom(layout, insets: host.place.insets))
        .animation(isStill ? nil : .easeOut(duration: 0.2), value: rows)
        .animation(isStill ? nil : .easeOut(duration: 0.2), value: host.lastingNotice)
        .animation(isStill ? .easeOut(duration: 0.2) : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.26), value: page)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

extension SheetBody where Footer == EmptyView {
    init(
        title: String, identifier: String, page: String = "", slide: PageSlide = .forward, rows: AnyHashable = 0,
        layout: CameraLayout, host: CameraHost, back: (() -> Void)? = nil, restore: (() -> Void)? = nil,
        close: @escaping () -> Void, @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title, identifier: identifier, page: page, slide: slide, rows: rows, layout: layout, host: host, back: back,
            restore: restore, close: close, content: content, footer: { EmptyView() })
    }
}

/// The measures around what scrolls in a sheet.
enum SheetSize {
    static let side = 18.0
    static let gap = 12.0
    static let header = 44.0

    static func top(_ layout: CameraLayout) -> Double { layout.isLandscape ? 10 : 14 }

    static func bottom(_ layout: CameraLayout, insets: EdgeInsets) -> Double {
        max(layout.isLandscape ? 12 : 18, insets.bottom - 8)
    }

    /// What a page has without scrolling, with no notice and nothing under it.
    static func room(_ layout: CameraLayout, insets: EdgeInsets) -> Double {
        layout.sheet().height - top(layout) - header - gap - bottom(layout, insets: insets)
    }
}

/// The way a page comes: from the side one goes on to, or from the one behind.
enum PageSlide {
    case forward, back

    static func between(_ old: SettingsPage?, _ new: SettingsPage?) -> PageSlide {
        depth(new) < depth(old) ? .back : .forward
    }

    private static func depth(_ page: SettingsPage?) -> Int {
        page.map { $0.parent == nil ? 1 : 2 } ?? 0
    }

    var from: Double { self == .forward ? 56 : -56 }

    /// The page of before is gone at once: never two of them to read.
    func transition(isStill: Bool) -> AnyTransition {
        .asymmetric(
            insertion: isStill ? .opacity : .offset(x: from).combined(with: .opacity),
            removal: .opacity.animation(.easeOut(duration: 0.1)))
    }
}

struct SheetHeader: View {
    let title: String
    var page = ""
    var back: (() -> Void)?
    var restore: (() -> Void)?
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let back {
                RoundButton(name: String(localized: "Indietro"), side: 44, action: back) { PlainIcon(.back).frame(width: 20, height: 20) }
                    .accessibilityIdentifier("sheet.back")
                    .transition(.opacity)
            }
            Text(title)
                .font(.title2.weight(.semibold))
                .fontWidth(.condensed)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.opacity)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(page)
            Spacer(minLength: 0)
            if let restore {
                RoundButton(name: String(localized: "Ripristina"), side: 44, action: restore) { PlainIcon(.restore).frame(width: 21, height: 21) }
                    .accessibilityIdentifier("sheet.restore")
                    .transition(.opacity)
            }
            RoundButton(name: String(localized: "Chiudi"), side: 44, action: close) { PlainIcon(.close).frame(width: 20, height: 20) }
                .accessibilityIdentifier("sheet.close")
        }
        .frame(height: SheetSize.header)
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
