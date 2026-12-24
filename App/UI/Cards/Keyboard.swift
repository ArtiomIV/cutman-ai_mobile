import SwiftUI
import UIKit

/// How far up something goes so that the keyboard does not hide it.
enum KeyboardDodge {
    static func offset(top: Double, height: Double, field: Double?, keyboard: Double, screen: Double) -> Double {
        guard keyboard > 0 else { return 0 }
        let free = screen - keyboard
        let whole = top + height - free
        guard whole > 0 else { return 0 }
        // 44: the status bar, or the island of a phone lying down.
        if top - whole >= 44 { return whole }
        guard let field else { return min(whole, max(0, top)) }
        return max(0, top + field + 12 - free)
    }
}

/// The height of the keyboard: these screens go under it on purpose.
struct KeyboardReader<Content: View>: View {
    @ViewBuilder let content: (Double) -> Content
    @State private var height = 0.0

    var body: some View {
        content(height)
            .animation(.easeOut(duration: 0.25), value: height)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                let screen = (note.object as? UIScreen)?.bounds.height ?? end.maxY
                height = max(0, screen - end.minY)
            }
    }
}
