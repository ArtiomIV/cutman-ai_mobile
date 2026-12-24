import CutmanAppModel
import SwiftUI

/// The colours of N4-N6 (the regia's A0 palette, dark).
enum Palette {
    static let background = Color(red: 0x0E / 255, green: 0x0F / 255, blue: 0x12 / 255)
    static let card = Color(red: 0x17 / 255, green: 0x18 / 255, blue: 0x1D / 255)
    static let border = Color(red: 0x2A / 255, green: 0x2B / 255, blue: 0x33 / 255)
    static let strongBorder = Color(red: 0x4A / 255, green: 0x4B / 255, blue: 0x55 / 255)
    static let text = Color(red: 0xEC / 255, green: 0xEA / 255, blue: 0xE4 / 255)
    static let muted = Color(red: 0xA3 / 255, green: 0xA1 / 255, blue: 0x99 / 255)
    static let dim = Color(red: 0x6B / 255, green: 0x6A / 255, blue: 0x65 / 255)
    static let yellow = Color(red: 0xD4 / 255, green: 0xAA / 255, blue: 0x2C / 255)
    static let blue = Color(red: 0x5B / 255, green: 0x8D / 255, blue: 0xEF / 255)
    static let green = Color(red: 0x3F / 255, green: 0xA9 / 255, blue: 0x6B / 255)
    /// The phone is hot (O15b).
    static let orange = Color(red: 0xE0 / 255, green: 0x82 / 255, blue: 0x3C / 255)
    static let red = Color(red: 0xE2 / 255, green: 0x48 / 255, blue: 0x3D / 255)
}

extension ColorRole {
    /// The colour of a role (the rule approved with N4-N6).
    var color: Color {
        switch self {
        case .sending: Palette.yellow
        case .verifying: Palette.blue
        case .delivered: Palette.green
        case .stopped: Palette.red
        case .neutral: Palette.muted
        }
    }

    /// The dot of a pill: grey a shade darker for «nothing to say».
    var dotColor: Color {
        self == .neutral ? Palette.dim : color
    }
}

/// A rounded card (N4-N6 `card`).
struct Card<Content: View>: View {
    var border: Color = Palette.border
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(border, lineWidth: 1))
    }
}

/// The status pill: a coloured dot and a short text.
struct StatusPill: View {
    let text: String
    let role: ColorRole

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(role.dotColor).frame(width: 8, height: 8)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Palette.text)
                .lineLimit(2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Palette.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Stato: \(text)")
    }
}

/// The three buttons of the mockups.
struct CutmanButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case ghost
        case danger
        case small
        /// Full: the answer to «Eliminare?».
        case destructive
    }

    let kind: Kind
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(kind == .small ? .subheadline : .body.weight(kind == .ghost ? .regular : .semibold))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: kind == .small ? 44 : 50)
            .padding(.horizontal, 12)
        return Group {
            switch kind {
            case .primary:
                label.foregroundStyle(Palette.background)
                    .background(Palette.yellow, in: RoundedRectangle(cornerRadius: 12))
            case .ghost, .small:
                label.foregroundStyle(Palette.text)
                    .overlay(RoundedRectangle(cornerRadius: kind == .small ? 10 : 12).strokeBorder(Palette.strongBorder))
            case .destructive:
                label.foregroundStyle(.white)
                    .background(Color(red: 0.72, green: 0.2, blue: 0.16), in: RoundedRectangle(cornerRadius: 12))
            case .danger:
                label.foregroundStyle(Palette.red)
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.red))
            }
        }
        .contentShape(Rectangle())
        .opacity(configuration.isPressed ? 0.7 : (isEnabled ? 1 : 0.45))
    }
}

extension ButtonStyle where Self == CutmanButtonStyle {
    static var primary: CutmanButtonStyle { CutmanButtonStyle(kind: .primary) }
    static var ghost: CutmanButtonStyle { CutmanButtonStyle(kind: .ghost) }
    static var danger: CutmanButtonStyle { CutmanButtonStyle(kind: .danger) }
    static var small: CutmanButtonStyle { CutmanButtonStyle(kind: .small) }
}

/// The round-ended buttons over the camera and in «modalità serata»: the
/// whole capsule is the touch target (at least 44 pt high).
struct CapsuleButtonStyle: ButtonStyle {
    var foreground = Palette.text
    var fill = Palette.background.opacity(0.6)
    var border = Palette.strongBorder

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body)
            .foregroundStyle(foreground)
            .padding(.horizontal, 22)
            .frame(minHeight: 44)
            .background(fill, in: Capsule())
            .overlay(Capsule().strokeBorder(border))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A screen of a tab: big title, dark background, scrolling content.
struct Screen<Content: View>: View {
    let tab: AppTab
    /// As a sheet over the camera: «Chiudi».
    var close: (() -> Void)?
    @ViewBuilder var content: Content

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    content
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Palette.background)
            .navigationTitle(tab.title)
            .toolbar {
                if let close {
                    ToolbarItem(placement: .confirmationAction) { Button("Chiudi", action: close) }
                }
            }
            .accessibilityIdentifier(tab.screenIdentifier)
        }
    }
}

/// A switch row inside a card (N5 «Invio automatico», N6 «Modalità serata»).
struct SwitchRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(Palette.text)
                Text(detail).font(.footnote).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(Palette.green)
    }
}

/// The message of the last action, above everything (sheets included).
struct ToastOverlay: ViewModifier {
    let toast: ToastCenter
    var isHidden = false

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let current = toast.current, !isHidden {
                HStack(alignment: .top, spacing: 10) {
                    if current.kind == .working {
                        ProgressView().tint(current.kind.role.color)
                    } else {
                        Image(systemName: current.kind == .done ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(current.kind.role.color)
                            .accessibilityHidden(true)
                    }
                    Text(current.text)
                        .font(.subheadline)
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(current.kind.role.color.opacity(0.8)))
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
                .id(current.id)
                .onTapGesture { toast.clear() }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityIdentifier("toast")
            }
        }
        .animation(.easeOut(duration: 0.2), value: toast.current)
    }
}

extension View {
    func toasts(_ toast: ToastCenter, isHidden: Bool = false) -> some View {
        modifier(ToastOverlay(toast: toast, isHidden: isHidden))
    }
}
