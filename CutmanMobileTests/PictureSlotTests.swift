import SwiftUI
import Testing
import UIKit

@testable import CutmanMobile

/// Where a card wants the live picture (`PictureSlot`).
@MainActor
@Suite("The place of the picture on a card", .serialized)
struct PictureSlotTests {
    @Observable
    final class Shown {
        var isTurned = false
        var place = PicturePlace()
    }

    struct Turning: View {
        @Bindable var shown: Shown

        var body: some View {
            ZStack {
                if shown.isTurned {
                    PictureSlot(place: $shown.place, state: .ready).frame(width: 160, height: 90)
                } else {
                    PictureSlot(place: $shown.place, state: .ready).frame(width: 90, height: 160)
                }
            }
            .coordinateSpace(name: PictureSlot.space)
        }
    }

    /// The defect of «Crea il tuo LUT» gone black: the old one spoke last.
    @Test("a turn: the picture goes to the new place and stays there, whatever the old one says while it leaves")
    func placeSurvivesTheOldOne() async throws {
        let shown = Shown()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Turning(shown: shown))
        window.isHidden = false
        defer { window.isHidden = true }
        try await wait { shown.place.rect?.width == 90 }
        // The old one stays until its animation ends.
        withAnimation(.linear(duration: 0.2)) { shown.isTurned = true }
        try await wait { shown.place.rect?.width == 160 }
        try await Task.sleep(for: .seconds(1))
        #expect(shown.place.rect?.width == 160)
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }
}
