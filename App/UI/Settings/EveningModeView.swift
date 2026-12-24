import CutmanAppModel
import SwiftUI

/// «Modalità serata» (N6, third phone): all black, the label big and dim,
/// how the sending goes. Any tap leaves.
struct EveningModeView: View {
    let model: AppModel

    var body: some View {
        // Landscape or a big text: it scrolls instead of being cut.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .contentShape(Rectangle())
        .onTapGesture { model.isEveningMode = false }
        .accessibilityIdentifier("screen.evening")
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    private var content: some View {
        let line = model.eveningLine
        return VStack(spacing: 18) {
            Spacer()
            Text(model.label ?? "—")
                .font(.system(size: 96, weight: .bold, design: .rounded))
                .foregroundStyle(Palette.dim)
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .padding(.horizontal, 24)
            Text(line.text)
                .font(.title3)
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
            if let progress = line.progress {
                ProgressView(value: progress)
                    .tint(Palette.dim)
                    .frame(width: 220)
                    .accessibilityHidden(true)
            }
            Text("Tieni l'app aperta e il telefono in carica.")
                .font(.subheadline)
                .foregroundStyle(Palette.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            Spacer()
            Button("Tocca per uscire") { model.isEveningMode = false }
                .buttonStyle(CapsuleButtonStyle(foreground: Palette.dim, fill: .clear, border: Palette.border))
                .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity)
    }
}
