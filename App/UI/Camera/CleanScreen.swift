import SwiftUI

/// Over the picture alone: whether it is recording, bottom left, and the way
/// back, which is everywhere.
struct CleanScreen: View {
    let host: CameraHost
    let isRecording: Bool
    let picture: CGRect
    @State private var isHintShown = true
    @Environment(\.accessibilityReduceMotion) private var isStill

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { host.showControls() }
            .overlay {
                ZStack {
                    if isHintShown {
                        Text("Tocca per tornare")
                            .font(.callout)
                            .foregroundStyle(Palette.text)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Palette.glass, in: Capsule())
                            .transition(.opacity)
                    }
                    // Little space, a hot phone: never hidden.
                    if let notice = host.lastingNotice {
                        CameraNoticeView(notice: notice) {}
                            .frame(maxWidth: 520)
                            .padding(12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                    state
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(14)
                }
                .place(picture)
                .allowsHitTesting(false)
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .task {
                try? await Task.sleep(for: .seconds(2))
                withAnimation(isStill ? nil : .easeOut(duration: 0.3)) { isHintShown = false }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Mostra i comandi")
            .accessibilityValue(
                [isRecording
                        ? String(localized: "Sta registrando")
                        : String(localized: "Non registra"), host.lastingNotice?.spoken].compactMap { $0 }.joined(separator: ". "))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { host.showControls() }
            .accessibilityIdentifier("camera.showControls")
    }

    private var state: some View {
        HStack(spacing: 6) {
            TimelineView(.animation(minimumInterval: 0.6, paused: !isRecording || isStill)) { context in
                let isLit = !isRecording || isStill || Int(context.date.timeIntervalSinceReferenceDate / 0.6) % 2 == 0
                Circle()
                    .fill(isRecording ? Palette.red : Palette.muted)
                    .frame(width: 9, height: 9)
                    .opacity(isLit ? 1 : 0.15)
            }
            Text(isRecording ? "REC" : "STOP")
                .condensed(.subheadline, .bold)
                .foregroundStyle(Palette.text)
        }
        .shadow(color: .black, radius: 2)
    }
}
