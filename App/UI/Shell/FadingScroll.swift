import SwiftUI

/// What scrolls in a sheet: when it goes on under the edge, it fades there.
struct FadingScroll<Content: View>: View {
    /// Told how high all there is, who asks.
    var height: Binding<Double>?
    @ViewBuilder let content: Content
    @State private var whole = 0.0
    @State private var shown = 0.0

    private var goesOn: Bool { whole > shown + 1 }
    private var fade: Double { 20 }

    var body: some View {
        ScrollView {
            content
                .onGeometryChange(for: Double.self) { $0.size.height } action: {
                    whole = $0
                    height?.wrappedValue = $0
                }
                // At the end nothing stays under it.
                .padding(.bottom, goesOn ? fade : 0)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onGeometryChange(for: Double.self) { $0.size.height } action: { shown = $0 }
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [Palette.sheet.opacity(0), Palette.sheet], startPoint: .top, endPoint: .bottom)
                .frame(height: fade)
                .opacity(goesOn ? 1 : 0)
                .allowsHitTesting(false)
        }
    }
}
