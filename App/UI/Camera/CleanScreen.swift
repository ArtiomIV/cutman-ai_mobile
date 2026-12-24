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
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Palette.text)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.6), in: Capsule())
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .padding(.bottom, 40)
                            .transition(.opacity)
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
            .accessibilityValue(isRecording ? "Sta registrando" : "Non registra")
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
                .font(.caption.weight(.bold))
                .foregroundStyle(Palette.text)
        }
        .shadow(color: .black, radius: 2)
    }
}
